import Foundation
import Combine
import UserNotifications
import DoseCore

@MainActor
final class SupplyReminderService: ObservableObject {
    nonisolated static let requestID = "dosetap_supply_order_reminder"
    nonisolated static let followUpRequestID = "dosetap_supply_order_followup"
    nonisolated static let allRequestIDs = [requestID, followUpRequestID]
    nonisolated static func owns(_ identifier: String) -> Bool {
        identifier == requestID || identifier == followUpRequestID
    }
    static let shared = SupplyReminderService(repository: .shared, client: SystemAlarmNotificationCenterClient())

    @Published private(set) var backup: SupplyBackup?
    @Published private(set) var estimate: SupplyEstimate?
    @Published private(set) var doseHistoryUnavailable = false
    @Published private(set) var status = "Not checked"
    @Published private(set) var followUpStatus: String?
    @Published private(set) var suggestedEarlierCallByDay: String?
    @Published private(set) var isBusy = false
    @Published private(set) var needsSettings = false
    @Published private(set) var isReminderDue = false
    @Published private(set) var scheduledFireDate: Date?
    private let repository: SessionRepository
    private let client: AlarmNotificationCenterClient
    private let now: () -> Date
    private let timeZone: () -> TimeZone
    private var reconcileAgain = false

    init(repository: SessionRepository, client: AlarmNotificationCenterClient,
         now: @escaping () -> Date = Date.init, timeZone: @escaping () -> TimeZone = { .current }) {
        self.repository = repository
        self.client = client
        self.now = now
        self.timeZone = timeZone
    }

    func reconcile(requestPermission: Bool = false) async {
        guard !isBusy else { reconcileAgain = true; return }
        isBusy = true
        defer { finish() }
        await reconcileLocked(requestPermission: requestPermission)
    }

    /// UI commands serialize source writes with OS effects. Dose commands never wait here.
    @discardableResult
    func change(requestPermission: Bool = false, _ mutation: (inout SupplyBackup) throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { finish() }
        do {
            var value = try repository.loadSupply()
            try mutation(&value)
            try repository.saveSupply(value)
            backup = value
        } catch {
            status = "Failed: \(error.localizedDescription)"
            return false
        }
        await reconcileLocked(requestPermission: requestPermission)
        return true
    }

    func save(_ entry: SupplyReminderEntry) async -> Bool {
        await change(requestPermission: true) { value in
            if var document = value.reminder {
                document.replace(with: entry, at: now())
                value.reminder = document
            } else {
                var entry = entry
                entry.changedAt = now()
                value.reminder = SupplyReminderDocument(current: entry)
            }
        }
    }

    func setHandledOrDisabled(handled: Bool) async {
        await change { value in
            guard var document = value.reminder else { return }
            var entry = document.current
            entry.enabled = false
            entry.handledAt = handled ? now() : nil
            document.replace(with: entry, at: now(), source: handled ? "handled" : "disabled")
            value.reminder = document
        }
    }

    func snoozeReminderOneDay() async -> Bool {
        let zone = timeZone()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let currentNow = now()
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: currentNow) else { return false }
        let parts = calendar.dateComponents([.year, .month, .day], from: tomorrow)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return false }
        let tomorrowDay = SupplyCivilDay.string(year: year, month: month, day: day)
        return await change(requestPermission: true) { value in
            if var document = value.reminder {
                var entry = document.current
                entry.mode = .reminderDate
                entry.year = year
                entry.month = month
                entry.day = day
                entry.enabled = true
                entry.handledAt = nil
                document.replace(with: entry, at: currentNow, source: "snoozed_tomorrow")
                value.reminder = document
            } else {
                try value.snoozeRefillCall(untilDay: tomorrowDay, at: currentNow, now: currentNow)
            }
        }
    }

    func markPharmacyCalled(expectedDeliveryDay: String? = nil) async -> Bool {
        let currentNow = now()
        return await change(requestPermission: expectedDeliveryDay != nil) { value in
            try value.markPharmacyCalled(at: currentNow, expectedDeliveryDay: expectedDeliveryDay, now: currentNow)
            if var document = value.reminder {
                var entry = document.current
                entry.enabled = false
                entry.handledAt = currentNow
                document.replace(with: entry, at: currentNow, source: "pharmacy_called")
                value.reminder = document
            }
        }
    }

    func setExpectedDelivery(day: String) async -> Bool {
        let currentNow = now()
        return await change(requestPermission: true) { value in
            try value.setExpectedDelivery(day: day, at: currentNow, now: currentNow)
        }
    }

    private struct DeliveryHistoryReadError: LocalizedError {
        var errorDescription: String? {
            "Could not read dose history to update the reminder. Delivery was not saved. Retry or save without moving the reminder."
        }
    }

    func recordDeliveryArrived(count: Int, receivedAt: Date, updateReminderToSuggested: Bool = false) async -> Bool {
        let currentNow = now()
        let zone = timeZone()
        return await change(requestPermission: updateReminderToSuggested) { value in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let receivedDay = min(calendar.startOfDay(for: receivedAt), currentNow)
            try value.recordDeliveryArrived(count: count, receivedAt: receivedDay, recordedAt: currentNow, now: currentNow)
            if updateReminderToSuggested {
                let today = SupplyCivilDay.dosingNightDay(for: currentNow, in: zone)
                // Without an effective plan this is a stock-only save. A requested
                // forecast with a plan must read history before committing either change.
                guard value.activeDosePlan(on: today)?.isValid == true else { return }
                let nights: [SupplyNightDoseRecord]
                do {
                    nights = try repository.supplyNightDoseRecords()
                } catch {
                    throw DeliveryHistoryReadError()
                }
                let lead = value.reminder?.current.leadDays ?? SupplyEstimateEngine.defaultLeadDays
                let updatedEst = SupplyEstimateEngine.estimate(supply: value, nightRecords: nights, todayDay: today, now: currentNow, leadDays: lead, timeZone: zone)
                if updatedEst.status == .available, let parts = SupplyCivilDay.dateComponents(from: updatedEst.callByDay) {
                    var entry = value.reminder?.current ?? SupplyReminderEntry(year: parts.year, month: parts.month, day: parts.day, hour: 9, minute: 0)
                    entry.mode = .beforeRunningOut
                    entry.year = parts.year
                    entry.month = parts.month
                    entry.day = parts.day
                    entry.leadDays = lead
                    entry.enabled = true
                    entry.handledAt = nil
                    entry.timeZonePolicy = "entered-time-zone-v1"
                    entry.enteredTimeZoneIdentifier = zone.identifier
                    if var doc = value.reminder {
                        doc.replace(with: entry, at: currentNow, source: "delivery_arrived")
                        value.reminder = doc
                    } else {
                        entry.changedAt = currentNow
                        entry.source = "delivery_arrived"
                        value.reminder = SupplyReminderDocument(current: entry)
                    }
                }
            }
        }
    }

    func adoptEarlierCallByDate(_ day: String) async -> Bool {
        guard let parts = SupplyCivilDay.dateComponents(from: day) else { return false }
        let currentNow = now()
        let zone = timeZone()
        return await change(requestPermission: true) { value in
            var entry = value.reminder?.current ?? SupplyReminderEntry(year: parts.year, month: parts.month, day: parts.day, hour: 9, minute: 0)
            entry.mode = .beforeRunningOut
            entry.year = parts.year
            entry.month = parts.month
            entry.day = parts.day
            entry.enabled = true
            entry.handledAt = nil
            entry.timeZonePolicy = "entered-time-zone-v1"
            entry.enteredTimeZoneIdentifier = zone.identifier
            if var doc = value.reminder {
                doc.replace(with: entry, at: currentNow, source: "adopted_call_by")
                value.reminder = doc
            } else {
                entry.changedAt = currentNow
                entry.source = "adopted_call_by"
                value.reminder = SupplyReminderDocument(current: entry)
            }
        }
    }

    func recordBottleStart(at date: Date) async -> Bool {
        await change { value in
            guard date <= now(), value.receipts == nil else { throw SupplyStorageError.invalid }
            value.bottleStarts.append(SupplyBottleStart(openedAt: date, recordedAt: now()))
        }
    }

    private func finish() {
        isBusy = false
        if reconcileAgain {
            reconcileAgain = false
            Task { await reconcile() }
        }
    }

    private func cancelPending() {
        client.removePendingRequests(withIdentifiers: [Self.requestID])
    }

    private func cancelFollowUp() {
        client.removePendingRequests(withIdentifiers: [Self.followUpRequestID])
        client.removeDeliveredNotifications(withIdentifiers: [Self.followUpRequestID])
    }

    private func cancel() {
        client.removePendingRequests(withIdentifiers: Self.allRequestIDs)
        client.removeDeliveredNotifications(withIdentifiers: Self.allRequestIDs)
    }

    private func stillCurrent(_ generation: UInt) -> Bool {
        guard generation == repository.supplyGeneration else {
            cancel()
            status = "Needs attention: supply information changed; checking again."
            reconcileAgain = true
            return false
        }
        return true
    }

    private func resolveFireDate(for entry: SupplyReminderEntry, estimate: SupplyEstimate?, zone: TimeZone) -> (date: Date, effectiveZone: TimeZone)? {
        let effectiveZone: TimeZone
        if entry.timeZonePolicy == "entered-time-zone-v1", let pinned = TimeZone(identifier: entry.enteredTimeZoneIdentifier) {
            effectiveZone = pinned
        } else {
            effectiveZone = zone
        }
        if entry.mode == .beforeRunningOut, let est = estimate, est.status == .available,
           let parts = SupplyCivilDay.dateComponents(from: est.callByDay) {
            var dynamic = entry
            dynamic.mode = .reminderDate
            dynamic.year = parts.year
            dynamic.month = parts.month
            dynamic.day = parts.day
            guard let date = dynamic.fireDate(in: effectiveZone) else { return nil }
            return (date, effectiveZone)
        }
        guard let date = entry.fireDate(in: effectiveZone) else { return nil }
        return (date, effectiveZone)
    }

    private func civilFireDate(day: String, hour: Int, minute: Int, zone: TimeZone) -> Date? {
        guard let parts = SupplyCivilDay.dateComponents(from: day) else { return nil }
        var entry = SupplyReminderEntry(year: parts.year, month: parts.month, day: parts.day, hour: hour, minute: minute)
        entry.mode = .reminderDate
        return entry.fireDate(in: zone)
    }

    private func reconcileLocked(requestPermission: Bool) async {
        needsSettings = false
        isReminderDue = false
        scheduledFireDate = nil
        suggestedEarlierCallByDay = nil
        followUpStatus = nil
        status = "Checking reminder…"
        backup = nil
        estimate = nil
        doseHistoryUnavailable = false
        var earlierDateCheckFailed = false
        defer {
            if earlierDateCheckFailed {
                status += " Could not read dose history to check for an earlier call-by date. Retry scheduling."
            }
        }
        do {
            let loaded = try repository.loadSupply()
            backup = loaded
            let generation = repository.supplyGeneration
            let zone = timeZone()
            let currentNow = now()
            let todayDay = SupplyCivilDay.dosingNightDay(for: currentNow, in: zone)
            let lead = loaded.reminder?.current.leadDays ?? SupplyEstimateEngine.defaultLeadDays
            do {
                let nightRecords = try repository.supplyNightDoseRecords()
                estimate = SupplyEstimateEngine.estimate(
                    supply: loaded,
                    nightRecords: nightRecords,
                    todayDay: todayDay,
                    now: currentNow,
                    leadDays: lead,
                    timeZone: zone
                )
            } catch {
                doseHistoryUnavailable = true
                if let entry = loaded.reminder?.current, entry.enabled, entry.handledAt == nil {
                    if entry.mode == .beforeRunningOut {
                        // Neither the call-by date nor its follow-up can be recomputed safely.
                        status = "Needs attention. Could not read dose history. Reminder and follow-up were not verified. Retry scheduling."
                        return
                    }
                    earlierDateCheckFailed = true
                }
            }
            let wf = loaded.refillWorkflow

            guard let entry = loaded.reminder?.current else {
                cancelPending()
                client.removeDeliveredNotifications(withIdentifiers: [Self.requestID])
                status = doseHistoryUnavailable
                    ? "No reminder set. Cannot estimate a date because dose history is unavailable. Retry reading history."
                    : "Disabled. No reminder set."
                await reconcileFollowUp(
                    backup: loaded,
                    primaryFireDate: nil,
                    hour: 9,
                    minute: 0,
                    zone: zone,
                    generation: generation,
                    requestPermission: requestPermission
                )
                return
            }
            guard entry.enabled, entry.handledAt == nil else {
                client.removePendingRequests(withIdentifiers: [Self.requestID])
                client.removeDeliveredNotifications(withIdentifiers: [Self.requestID])
                status = entry.handledAt == nil ? "Disabled" : "Handled. Acknowledged in DoseTap"
                if doseHistoryUnavailable {
                    status += ". Cannot estimate a date because dose history is unavailable. Retry reading history."
                }
                await reconcileFollowUp(
                    backup: loaded,
                    primaryFireDate: nil,
                    hour: entry.hour,
                    minute: entry.minute,
                    zone: zone,
                    generation: generation,
                    requestPermission: requestPermission
                )
                return
            }
            if entry.mode == .beforeRunningOut && estimate?.status != .available {
                cancelPending()
                status = "Needs attention. Check your supply and prescribed amounts to estimate a reminder date."
                await reconcileFollowUp(backup: loaded, primaryFireDate: nil, hour: entry.hour, minute: entry.minute,
                                        zone: zone, generation: generation, requestPermission: requestPermission)
                return
            }
            guard let resolved = resolveFireDate(for: entry, estimate: estimate, zone: zone) else {
                cancelPending(); cancelFollowUp()
                status = "Needs attention: this local time does not exist. Choose another time."
                return
            }
            let fireDate = resolved.date
            let effectiveZone = resolved.effectiveZone
            scheduledFireDate = fireDate

            // Never move a manually set date later; offer "Use earlier date" if suggestion is earlier.
            if entry.mode != .beforeRunningOut, let est = estimate, est.status == .available {
                let manualDay = SupplyCivilDay.dayString(for: fireDate, in: effectiveZone)
                if est.callByDay < manualDay {
                    suggestedEarlierCallByDay = est.callByDay
                }
            }

            guard fireDate > currentNow else {
                // Keep any delivered notification in Notification Center until the user
                // explicitly marks it handled, disables, deletes, or reschedules it.
                cancelPending()
                isReminderDue = (wf?.phase != .called && wf?.phase != .deliveryExpected)
                status = "Needs attention: reminder date has arrived. Mark handled or choose a new date."
                await reconcileFollowUp(
                    backup: loaded,
                    primaryFireDate: fireDate,
                    hour: entry.hour,
                    minute: entry.minute,
                    zone: effectiveZone,
                    generation: generation,
                    requestPermission: requestPermission
                )
                return
            }
            var authorization = await client.authorizationStatus()
            guard stillCurrent(generation) else { return }
            if authorization == .notDetermined && requestPermission {
                _ = try await client.requestAuthorization(options: [.alert, .sound])
                guard stillCurrent(generation) else { return }
                authorization = await client.authorizationStatus()
                guard stillCurrent(generation) else { return }
            }
            guard authorization == .authorized || authorization == .provisional || authorization == .ephemeral else {
                cancel(); needsSettings = authorization == .denied
                status = "Needs attention: allow notifications to schedule this reminder."
                return
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = effectiveZone
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
            parts.timeZone = effectiveZone
            parts.calendar = calendar
            let content = UNMutableNotificationContent()
            content.title = "DoseTap"
            content.body = "DoseTap reminder due."
            content.sound = .default
            content.userInfo = ["supplyRevision": entry.revision.uuidString]
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: Self.requestID, content: content, trigger: trigger)
            let pending = await client.pendingRequests()
            guard stillCurrent(generation) else { return }
            if !pending.contains(where: { matches($0, expected: request, fireDate: fireDate) }) {
                // Replacing this stable identifier cannot touch a medication alarm.
                client.removePendingRequests(withIdentifiers: [Self.requestID])
                client.removeDeliveredNotifications(withIdentifiers: [Self.requestID])
                try await client.add(request)
                guard stillCurrent(generation) else { return }
            }
            let verified = await client.pendingRequests()
            guard stillCurrent(generation) else { return }
            guard verified.contains(where: { matches($0, expected: request, fireDate: fireDate) }) else {
                cancel(); status = "Failed: iOS did not confirm the reminder. Retry scheduling."; return
            }
            status = "Scheduled: \(fireDate.formatted(date: .abbreviated, time: .shortened)) (\(effectiveZone.identifier))"
            await reconcileFollowUp(
                backup: loaded,
                primaryFireDate: fireDate,
                hour: entry.hour,
                minute: entry.minute,
                zone: effectiveZone,
                generation: generation,
                requestPermission: false
            )
        } catch {
            cancel()
            status = "Failed: \(error.localizedDescription) Retry scheduling."
        }
    }

    /// Decision D3: schedule one follow-up alert 2 days after call-by if not marked called,
    /// OR 1 day after an expected delivery date if delivery has not arrived.
    private func reconcileFollowUp(
        backup: SupplyBackup,
        primaryFireDate: Date?,
        hour: Int,
        minute: Int,
        zone: TimeZone,
        generation: UInt,
        requestPermission: Bool
    ) async {
        let currentNow = now()
        let wf = backup.refillWorkflow
        let targetDay: String?
        let kind: String

        if wf?.phase == .deliveryExpected, let expectedDay = wf?.expectedDeliveryDay {
            targetDay = SupplyCivilDay.addDays(1, to: expectedDay)
            kind = "late_delivery"
        } else if let primary = primaryFireDate,
                  wf?.phase != .called && wf?.phase != .deliveryExpected {
            let primaryDay = SupplyCivilDay.dayString(for: primary, in: zone)
            targetDay = SupplyCivilDay.addDays(2, to: primaryDay)
            kind = "call_followup"
        } else {
            cancelFollowUp()
            return
        }

        guard let targetDay, let followUpDate = civilFireDate(day: targetDay, hour: hour, minute: minute, zone: zone) else {
            cancelFollowUp()
            followUpStatus = "Needs attention: this follow-up time does not exist. Choose another reminder time."
            return
        }
        guard followUpDate > currentNow else {
            cancelFollowUp()
            return
        }

        var authorization = await client.authorizationStatus()
        guard stillCurrent(generation) else { return }
        if authorization == .notDetermined && requestPermission {
            do {
                _ = try await client.requestAuthorization(options: [.alert, .sound])
            } catch {
                guard stillCurrent(generation) else { return }
                cancelFollowUp()
                followUpStatus = "Needs attention: could not request permission for the follow-up. Retry scheduling."
                return
            }
            guard stillCurrent(generation) else { return }
            authorization = await client.authorizationStatus()
            guard stillCurrent(generation) else { return }
        }
        guard authorization == .authorized || authorization == .provisional || authorization == .ephemeral else {
            cancelFollowUp()
            needsSettings = authorization == .denied
            followUpStatus = "Needs attention: allow notifications to schedule the follow-up."
            return
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: followUpDate)
        parts.timeZone = zone
        parts.calendar = calendar
        let content = UNMutableNotificationContent()
        content.title = "DoseTap"
        content.body = "DoseTap reminder due."
        content.sound = .default
        content.userInfo = ["supplyFollowUpKind": kind]
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: Self.followUpRequestID, content: content, trigger: trigger)
        var pending = await client.pendingRequests()
        guard stillCurrent(generation) else { return }
        if !pending.contains(where: { matches($0, expected: request, fireDate: followUpDate) }) {
            client.removePendingRequests(withIdentifiers: [Self.followUpRequestID])
            do {
                try await client.add(request)
            } catch {
                guard stillCurrent(generation) else { return }
                cancelFollowUp()
                followUpStatus = "Needs attention: could not schedule the follow-up. Retry scheduling."
                return
            }
            guard stillCurrent(generation) else { return }
            pending = await client.pendingRequests()
            guard stillCurrent(generation) else { return }
            guard pending.contains(where: { matches($0, expected: request, fireDate: followUpDate) }) else {
                cancelFollowUp()
                followUpStatus = "Needs attention: iOS did not confirm the follow-up. Retry scheduling."
                return
            }
        }
        followUpStatus = kind == "late_delivery"
            ? "Late-delivery follow-up: \(followUpDate.formatted(date: .abbreviated, time: .shortened))"
            : "Follow-up if uncalled: \(followUpDate.formatted(date: .abbreviated, time: .shortened))"
    }

    private func matches(_ actual: UNNotificationRequest, expected: UNNotificationRequest, fireDate: Date) -> Bool {
        let key = expected.identifier == Self.requestID ? "supplyRevision" : "supplyFollowUpKind"
        guard actual.identifier == expected.identifier,
              let value = expected.content.userInfo[key] as? String, actual.content.userInfo[key] as? String == value,
              actual.content.body == expected.content.body,
              let trigger = actual.trigger as? UNCalendarNotificationTrigger,
              let expectedTrigger = expected.trigger as? UNCalendarNotificationTrigger,
              !trigger.repeats, trigger.dateComponents == expectedTrigger.dateComponents,
              let next = trigger.nextTriggerDate() else { return false }
        return abs(next.timeIntervalSince(fireDate)) < 1
    }
}
