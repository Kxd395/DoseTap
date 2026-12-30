import XCTest
import DoseCore
import UserNotifications
import SQLite3
@testable import DoseTap

@MainActor
final class SupplyReminderServiceTests: XCTestCase {
    final class Client: AlarmNotificationCenterClient {
        var authorization: UNAuthorizationStatus = .authorized
        var requests: [String: UNNotificationRequest] = [:]
        var removed: [String] = []
        var dropsAdds = false
        var failsAdds = false
        var failsAuthorization = false
        var mismatchesTrigger = false
        var onAdd: (() -> Void)?
        var onAddAsync: (() async -> Void)?
        var delivered: Set<String>?
        var ignoresDeliveredRemovals = false
        var onPending: (() -> Void)?
        var onPendingAsync: (() async -> Void)?
        var ignoresRemovals = false
        func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
        func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
            if failsAuthorization { throw SupplyStorageError.unavailable }
            return authorization == .authorized
        }
        func authorizationStatus() async -> UNAuthorizationStatus { authorization }
        func add(_ request: UNNotificationRequest) async throws {
            if failsAdds { throw SupplyStorageError.unavailable }
            onAdd?()
            await onAddAsync?()
            if !dropsAdds {
                requests[request.identifier] = mismatchesTrigger
                    ? UNNotificationRequest(identifier: request.identifier, content: request.content,
                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 600, repeats: false)) : request
            }
        }
        func pendingRequests() async -> [UNNotificationRequest] {
            await onPendingAsync?(); onPending?(); return Array(requests.values)
        }
        func removePendingRequests(withIdentifiers identifiers: [String]) {
            removed += identifiers
            if ignoresRemovals { return }
            for id in identifiers { requests[id] = nil }
        }
        func deliveredIdentifiers() async -> [String]? { delivered.map { Array($0) } }
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
            removed += identifiers
            if !ignoresDeliveredRemovals { delivered?.subtract(identifiers) }
        }
    }
    private func entry() -> SupplyReminderEntry {
        SupplyReminderEntry(year: 2035, month: 10, day: 4, hour: 9, minute: 0)
    }

    private func checkedReminder(_ mode: SupplyReminderDateMode, storage: EventStorage, client: Client) throws -> SupplyReminderService {
        let clock = try XCTUnwrap(ISO8601DateFormatter().date(from: "2035-07-01T14:00:00Z"))
        var reminder = entry()
        reminder.mode = mode
        var supply = SupplyBackup(reminder: SupplyReminderDocument(current: reminder))
        try supply.recordShelfCheck(
            .init(checkedAt: clock, checkedDay: "2035-07-01", recordedAt: clock, sealedBottleCount: 0, openBottle: .full),
            plan: .init(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2035-07-01", recordedAt: clock), now: clock)
        try storage.saveSupply(supply)
        return SupplyReminderService(repository: SessionRepository(storage: storage), client: client,
                                     now: { clock }, timeZone: { TimeZone(secondsFromGMT: 0)! })
    }

    func testHistoryReadFailurePreservesAutomaticReminderAndFollowUpUntilRetry() async throws {
        let storage = EventStorage.inMemory(), client = Client()
        let service = try checkedReminder(.beforeRunningOut, storage: storage, client: client)
        await service.reconcile()
        let original = client.requests
        XCTAssertEqual(Set(original.keys), Set(SupplyReminderService.allRequestIDs))
        client.removed.removeAll()
        client.onAdd = { XCTFail("Unreadable history must not replace an existing request") }
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
        await service.reconcile()
        XCTAssertTrue(client.removed.isEmpty)
        XCTAssertEqual(client.requests, original)
        XCTAssertNil(service.estimate)
        XCTAssertNil(service.scheduledFireDate)
        XCTAssertNil(service.followUpStatus)
        XCTAssertFalse(service.isReminderDue)
        XCTAssertTrue(service.status.contains("dose history") && service.status.contains("Retry"), service.status)
        XCTAssertFalse(service.status.hasPrefix("Scheduled:"))

        client.onAdd = nil
        client.requests.removeAll()
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE unavailable_doses RENAME TO dose_events", nil, nil, nil), SQLITE_OK)
        await service.reconcile()
        XCTAssertEqual(service.estimate?.callByDay, "2035-07-04")
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"), service.status)
        XCTAssertNotNil(service.followUpStatus)
        XCTAssertEqual(Set(client.requests.keys), Set(original.keys))
    }

    func testCorruptHistoryKeepsManualDateAndRestoresEarlierSuggestionOnRetry() async throws {
        let storage = EventStorage.inMemory(), client = Client()
        let service = try checkedReminder(.reminderDate, storage: storage, client: client)
        await service.reconcile()
        let manual = try XCTUnwrap(service.scheduledFireDate)
        XCTAssertEqual(service.suggestedEarlierCallByDay, "2035-07-04")
        let corrupt = "INSERT INTO dose_events (id,event_type,timestamp,session_date,session_id) VALUES ('bad','dose1','invalid','2035-06-30','s1')"
        XCTAssertEqual(sqlite3_exec(storage.db, corrupt, nil, nil, nil), SQLITE_OK)
        client.removed.removeAll()
        await service.reconcile()
        XCTAssertTrue(client.removed.isEmpty)
        XCTAssertEqual(service.scheduledFireDate, manual)
        XCTAssertNil(service.estimate)
        XCTAssertNil(service.suggestedEarlierCallByDay)
        XCTAssertTrue(service.status.hasPrefix("Scheduled:") && service.status.contains("dose history"), service.status)
        client.requests.removeAll()
        client.dropsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Failed:") && service.status.contains("dose history"), service.status)
        client.dropsAdds = false
        XCTAssertEqual(sqlite3_exec(storage.db, "DELETE FROM dose_events WHERE id = 'bad'", nil, nil, nil), SQLITE_OK)
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"), service.status)
        XCTAssertEqual(service.suggestedEarlierCallByDay, "2035-07-04")
        XCTAssertFalse(service.status.contains("dose history"))
    }

    func testHistoryReadFailureStillAllowsHandlingAndDisablingAutomaticReminders() async throws {
        for handled in [true, false] {
            let storage = EventStorage.inMemory(), client = Client()
            let service = try checkedReminder(.beforeRunningOut, storage: storage, client: client)
            await service.reconcile()
            client.delivered = [SupplyReminderService.requestID]
            XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
            await service.setHandledOrDisabled(handled: handled)
            XCTAssertTrue(client.requests.isEmpty)
            XCTAssertEqual(client.delivered, [])
            XCTAssertTrue(service.status.hasPrefix(handled ? "Handled" : "Disabled"), service.status)
        }
    }

    func testDeferredSupplyPlanDoesNotSchedulePlaceholderDate() async throws {
        let client = Client(), repo = SessionRepository(storage: EventStorage.inMemory())
        let service = SupplyReminderService(repository: repo, client: client)
        var reminder = entry()
        reminder.mode = .beforeRunningOut
        _ = await service.save(reminder)
        _ = await service.recordDeliveryArrived(count: 2, receivedAt: Date(), updateReminderToSuggested: true)
        XCTAssertEqual(try repo.loadSupply().effectiveSealedBottleCount, 2)
        XCTAssertEqual(service.estimate?.status, .needsCheck)
        XCTAssertNil(service.scheduledFireDate)
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertFalse(service.isReminderDue)
    }

    func testUnreadableDoseHistoryExplainsMissingEstimateEvenBeforeSettingAReminder() async throws {
        let storage = EventStorage.inMemory(), client = Client()
        let service = SupplyReminderService(repository: SessionRepository(storage: storage), client: client)
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
        await service.reconcile()
        XCTAssertNil(service.estimate)
        XCTAssertTrue(service.doseHistoryUnavailable)
        XCTAssertTrue(service.status.contains("dose history"), service.status)
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE unavailable_doses RENAME TO dose_events", nil, nil, nil), SQLITE_OK)
        await service.reconcile()
        XCTAssertFalse(service.doseHistoryUnavailable)
        XCTAssertFalse(service.status.contains("dose history"))
    }

    func testDisabledAndHandledRemindersExplainReadFailureWithoutReactivating() async throws {
        for handled in [false, true] {
            let storage = EventStorage.inMemory(), client = Client()
            let service = try checkedReminder(.beforeRunningOut, storage: storage, client: client)
            await service.setHandledOrDisabled(handled: handled)
            XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
            await service.reconcile()
            XCTAssertTrue(service.status.hasPrefix(handled ? "Handled" : "Disabled"), service.status)
            XCTAssertTrue(service.status.contains("dose history"), service.status)
            XCTAssertTrue(service.doseHistoryUnavailable)
            XCTAssertTrue(client.requests.isEmpty)
        }
    }

    func testDeferredPlanCanStillRecordStockWhenDoseHistoryIsUnavailable() async throws {
        let storage = EventStorage.inMemory(), client = Client()
        let repo = SessionRepository(storage: storage)
        let service = SupplyReminderService(repository: repo, client: client)
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
        let saved = await service.recordDeliveryArrived(count: 2, receivedAt: Date(), updateReminderToSuggested: true)
        XCTAssertTrue(saved)
        let value = try repo.loadSupply()
        XCTAssertEqual(value.effectiveSealedBottleCount, 2)
        XCTAssertNil(value.currentDosePlan)
        XCTAssertNil(value.reminder)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testSupplyPlanRequiresBothAmountsOrExplicitSingleDose() {
        var plan = SupplyPlanDraft()
        XCTAssertTrue(plan.isDeferred)
        plan.first = "3.125"
        XCTAssertFalse(plan.isDeferred)
        XCTAssertNil(plan.amounts)
        plan.second = "2.0001"
        XCTAssertNil(plan.amounts)
        plan.second = "2,25"
        XCTAssertEqual(plan.amounts?.first, 3125)
        XCTAssertEqual(plan.amounts?.second, 2250)
        plan.singleDose = true
        XCTAssertEqual(plan.amounts?.second, 0)
    }

    func testReplaceRetryHandledAndDisableOnlyTouchSupplyRole() async throws {
        let client = Client()
        client.requests["dosetap_dose2_alarm"] = UNNotificationRequest(identifier: "dosetap_dose2_alarm",
            content: UNMutableNotificationContent(), trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let service = SupplyReminderService(repository: repo, client: client)
        let firstSave = await service.save(entry())
        XCTAssertTrue(firstSave)
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"), service.status)
        var changed = entry(); changed.day = 5
        _ = await service.save(changed)
        await service.reconcile()
        XCTAssertEqual(client.requests.count, 3)
        XCTAssertEqual(try repo.loadSupply().reminder?.history.count, 1)
        await service.setHandledOrDisabled(handled: true)
        XCTAssertTrue(service.status.hasPrefix("Handled"))
        XCTAssertEqual(Set(client.requests.keys), ["dosetap_dose2_alarm"])
        XCTAssertEqual(Set(client.removed), Set(SupplyReminderService.allRequestIDs))
    }

    func testPermissionFailureSilentDropAndRetryRetainSourceWithoutFalseSuccess() async throws {
        let client = Client()
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let service = SupplyReminderService(repository: repo, client: client)
        client.authorization = .denied
        _ = await service.save(entry())
        XCTAssertTrue(service.needsSettings)
        XCTAssertNotNil(try repo.loadSupply().reminder)
        client.authorization = .authorized
        client.dropsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Failed:"))
        client.dropsAdds = false
        client.failsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Failed:"))
        client.failsAdds = false
        client.mismatchesTrigger = true
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Failed:"))
        client.mismatchesTrigger = false
        await service.reconcile()
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"))
    }

    func testDeliveryFollowUpReportsPermissionAndSchedulingFailuresThenVerifiesRetry() async throws {
        let client = Client(), repo = SessionRepository(storage: EventStorage.inMemory())
        let service = SupplyReminderService(repository: repo, client: client)
        let followUp = SupplyReminderService.followUpRequestID
        client.authorization = .denied
        let saved = await service.setExpectedDelivery(day: "2035-10-04")
        XCTAssertTrue(saved)
        XCTAssertTrue(service.needsSettings)
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        let original = try repo.loadSupply()
        XCTAssertEqual(original.refillWorkflow?.phase, .deliveryExpected)

        client.authorization = .notDetermined
        client.failsAuthorization = true
        await service.reconcile(requestPermission: true)
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        XCTAssertFalse(service.needsSettings)
        client.authorization = .authorized
        client.failsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        client.failsAdds = false
        client.dropsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        client.dropsAdds = false
        client.mismatchesTrigger = true
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        XCTAssertNil(client.requests[followUp])
        client.mismatchesTrigger = false
        client.onPending = { [weak client] in
            guard let request = client?.requests[followUp] else { return }
            let content = UNMutableNotificationContent()
            content.body = request.content.body
            content.userInfo = ["supplyFollowUpKind": "call_followup"]
            client?.requests[followUp] = UNNotificationRequest(identifier: followUp, content: content, trigger: request.trigger)
        }
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        XCTAssertNil(client.requests[followUp])
        client.onPending = nil
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Late-delivery follow-up:") == true)
        XCTAssertEqual(client.requests[followUp]?.content.userInfo["supplyFollowUpKind"] as? String, "late_delivery")
        XCTAssertEqual(try repo.loadSupply(), original)
    }

    func testFailedCallFollowUpPreservesVerifiedPrimaryAndDeliveredDueAlert() async throws {
        let client = Client(), repo = SessionRepository(storage: EventStorage.inMemory())
        var clock = try XCTUnwrap(ISO8601DateFormatter().date(from: "2035-10-03T14:00:00Z"))
        let service = SupplyReminderService(repository: repo, client: client, now: { clock },
                                            timeZone: { TimeZone(secondsFromGMT: 0)! })
        _ = await service.save(entry())
        let primary = SupplyReminderService.requestID
        let followUp = SupplyReminderService.followUpRequestID
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Follow-up if uncalled:") == true)
        client.requests[followUp] = nil
        client.dropsAdds = true
        await service.reconcile()
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"))
        XCTAssertNotNil(client.requests[primary])

        clock = clock.addingTimeInterval(86_400)
        client.delivered = [primary]
        client.authorization = .denied
        await service.reconcile()
        XCTAssertTrue(service.isReminderDue)
        XCTAssertTrue(service.needsSettings)
        XCTAssertTrue(service.followUpStatus?.hasPrefix("Needs attention") == true)
        XCTAssertEqual(client.delivered, [primary])
    }

    func testRequestedReminderUpdateReadFailureDoesNotPartiallySaveDeliveryOrBlockStockOnly() async throws {
        let storage = EventStorage.inMemory(), client = Client()
        let repo = SessionRepository(storage: storage)
        let clock = try XCTUnwrap(ISO8601DateFormatter().date(from: "2035-07-01T14:00:00Z"))
        let service = SupplyReminderService(repository: repo, client: client, now: { clock },
                                            timeZone: { TimeZone(secondsFromGMT: 0)! })
        _ = await service.save(entry())
        _ = await service.change {
            try $0.recordDosePlan(.init(dose1Mg: 4_500, dose2Mg: 0, effectiveDay: "2035-07-01", recordedAt: clock), now: clock)
        }
        let original = try repo.loadSupply()
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE dose_events RENAME TO unavailable_doses", nil, nil, nil), SQLITE_OK)
        let combined = await service.recordDeliveryArrived(count: 2, receivedAt: clock, updateReminderToSuggested: true)
        XCTAssertFalse(combined)
        XCTAssertTrue(service.status.hasPrefix("Failed:"))
        XCTAssertEqual(try repo.loadSupply(), original)
        XCTAssertNotNil(client.requests[SupplyReminderService.requestID])

        let stockOnly = await service.recordDeliveryArrived(count: 2, receivedAt: clock, updateReminderToSuggested: false)
        XCTAssertTrue(stockOnly)
        XCTAssertEqual(try repo.loadSupply().effectiveSealedBottleCount, 2)
        XCTAssertEqual(try repo.loadSupply().reminder, original.reminder)
    }

    func testResetDuringAddCannotResurrectRequestAndBottleStartDoesNotMoveDate() async throws {
        let client = Client()
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let service = SupplyReminderService(repository: repo, client: client)
        _ = await service.save(entry())
        let original = try repo.loadSupply().reminder
        _ = await service.recordBottleStart(at: Date().addingTimeInterval(-60))
        XCTAssertEqual(try repo.loadSupply().reminder, original)
        XCTAssertEqual(try repo.loadSupply().bottleStarts.count, 1)
        client.requests.removeAll()
        client.onAdd = { repo.clearAllData() }
        await service.reconcile()
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertNil(try repo.loadSupply().reminder)
    }

    func testFailedSupplyWriteDoesNotPreventDoseRecordAndPastReminderNeedsAttention() async throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage)
        let service = SupplyReminderService(repository: repo, client: Client())
        var past = entry(); past.year = 2001
        _ = await service.save(past)
        let savedSource = try repo.loadSupply().reminder?.current
        XCTAssertTrue(service.status.hasPrefix("Needs attention:"))
        var invalid = entry(); invalid.day = 99
        let saved = await service.save(invalid)
        XCTAssertFalse(saved)
        let doseAt = Date()
        repo.setDose1Time(doseAt)
        XCTAssertEqual(repo.dose1Time, doseAt)
        XCTAssertEqual(try repo.loadSupply().reminder?.current, savedSource)
    }
    func testTrackedOpeningWriteFailureAndStableRetryPreserveDosesAndReminder() async throws {
        let storage = EventStorage.inMemory(), repo = SessionRepository(storage: storage)
        let client = Client(), now = Date(), receipt = UUID(), opening = UUID()
        let doseTime = now.addingTimeInterval(-60)
        repo.setDose1Time(doseTime)
        let doseAlarm = "dosetap_dose2_alarm"
        client.requests[doseAlarm] = UNNotificationRequest(identifier: doseAlarm,
            content: UNMutableNotificationContent(), trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
        let service = SupplyReminderService(repository: repo, client: client, now: { now })
        let reminderSaved = await service.save(entry())
        XCTAssertTrue(reminderSaved)
        let received = await service.change {
            try $0.receiveBottles(id: receipt, count: 3, receivedAt: doseTime, recordedAt: now, now: now)
        }
        XCTAssertTrue(received)
        let before = try repo.loadSupply()
        XCTAssertEqual(sqlite3_exec(storage.db, "PRAGMA query_only = ON", nil, nil, nil), SQLITE_OK)
        let failed = await service.change {
            try $0.startFullXYWAVBottle(id: opening, receiptID: receipt, openedAt: now, recordedAt: now, now: now)
        }
        XCTAssertFalse(failed)
        XCTAssertEqual(try repo.loadSupply(), before)
        XCTAssertEqual(service.backup, before)
        XCTAssertEqual(sqlite3_exec(storage.db, "PRAGMA query_only = OFF", nil, nil, nil), SQLITE_OK)
        for _ in 0..<2 {
            let saved = await service.change {
                try $0.startFullXYWAVBottle(id: opening, receiptID: receipt, openedAt: now, recordedAt: now, now: now)
            }
            XCTAssertTrue(saved)
        }
        let after = try repo.loadSupply()
        XCTAssertEqual(after.bottleStarts.count, 1)
        XCTAssertEqual(after.trackedUnopenedBottleCount, 2)
        XCTAssertEqual(after.remainingBottleMg(opening), 90_000)
        XCTAssertEqual(after.quantityEntries?.count, 1)
        XCTAssertEqual(after.reminder, before.reminder)
        XCTAssertEqual(repo.dose1Time, doseTime)
        XCTAssertNotNil(client.requests[doseAlarm])
        XCTAssertFalse(client.removed.contains(doseAlarm))
    }

    func testLegacyOpeningCommandCannotBypassTrackedReceiptSelection() async throws {
        let repo = SessionRepository(storage: EventStorage.inMemory()), now = Date()
        let service = SupplyReminderService(repository: repo, client: Client(), now: { now })
        let received = await service.change {
            try $0.receiveBottles(id: UUID(), count: 3, receivedAt: now, recordedAt: now, now: now)
        }
        XCTAssertTrue(received)
        let before = try repo.loadSupply()
        let saved = await service.recordBottleStart(at: now)
        XCTAssertFalse(saved)
        XCTAssertEqual(try repo.loadSupply(), before)
        XCTAssertEqual(service.backup, before)
        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(repo.dose2Time)
    }

    func testDueReminderPreservesDeliveredNotificationUntilHandledOrSnoozed() async throws {
        let client = Client()
        client.delivered = [SupplyReminderService.requestID]
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let utc = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateFormatter().date(from: "2035-07-06T14:00:00Z")!
        let service = SupplyReminderService(repository: repo, client: client, now: { now }, timeZone: { utc })
        let due = SupplyReminderEntry(year: 2035, month: 7, day: 6, hour: 9, minute: 0)
        let saved = await service.save(due)
        XCTAssertTrue(saved)
        XCTAssertTrue(service.isReminderDue)
        XCTAssertNotNil(service.scheduledFireDate)
        XCTAssertTrue(service.status.hasPrefix("Needs attention:"))
        XCTAssertEqual(client.delivered, [SupplyReminderService.requestID], "Reconciling a due reminder must not erase the delivered Notification Center alert")

        // Snoozing one day replaces and schedules for tomorrow and clears delivered.
        let snoozed = await service.snoozeReminderOneDay()
        XCTAssertTrue(snoozed)
        XCTAssertFalse(service.isReminderDue)
        XCTAssertTrue(service.status.hasPrefix("Scheduled:"))
        XCTAssertEqual(client.delivered, [])
        let current = try XCTUnwrap(repo.loadSupply().reminder?.current)
        XCTAssertEqual(current.day, 7)
        XCTAssertEqual(current.source, "snoozed_tomorrow")
    }

    func testBeforeRunningOutModeSchedulesCallByAndFollowUpAndAdvancesThroughCallStates() async throws {
        let client = Client()
        client.requests["dosetap_dose2_alarm"] = UNNotificationRequest(identifier: "dosetap_dose2_alarm",
            content: UNMutableNotificationContent(), trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let utc = TimeZone(secondsFromGMT: 0)!
        var clock = ISO8601DateFormatter().date(from: "2035-07-01T14:00:00Z")!
        let service = SupplyReminderService(repository: repo, client: client, now: { clock }, timeZone: { utc })

        // 1 full bottle (90 g) + 0 sealed at 9 g/night -> 10 nights -> out Jul 11 -> call by Jul 4.
        let checked = await service.change { value in
            try value.recordShelfCheck(
                SupplyShelfCheck(checkedAt: clock, checkedDay: "2035-07-01", recordedAt: clock, sealedBottleCount: 0, openBottle: .full),
                plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2035-07-01", recordedAt: clock),
                now: clock
            )
        }
        XCTAssertTrue(checked)
        var entry = SupplyReminderEntry(year: 2035, month: 7, day: 1, hour: 9, minute: 0)
        entry.mode = .beforeRunningOut
        entry.leadDays = 7
        entry.timeZonePolicy = "entered-time-zone-v1"
        entry.enteredTimeZoneIdentifier = "GMT"
        let saved = await service.save(entry)
        XCTAssertTrue(saved)
        XCTAssertEqual(service.estimate?.callByDay, "2035-07-04")
        XCTAssertNotNil(client.requests[SupplyReminderService.requestID])
        XCTAssertNotNil(client.requests[SupplyReminderService.followUpRequestID], "D3: 2-day uncalled follow-up must be scheduled")
        XCTAssertNotNil(client.requests["dosetap_dose2_alarm"])

        // Mark called with expected delivery Jul 9 -> switches follow-up to Jul 10 (late delivery).
        clock = clock.addingTimeInterval(60)
        let called = await service.markPharmacyCalled(expectedDeliveryDay: "2035-07-09")
        XCTAssertTrue(called)
        XCTAssertEqual(try repo.loadSupply().refillWorkflow?.phase, .deliveryExpected)
        XCTAssertEqual(client.requests[SupplyReminderService.followUpRequestID]?.content.userInfo["supplyFollowUpKind"] as? String, "late_delivery")

        // Delivery arrives (3 bottles) + update reminder -> resets workflow to idle and pushes call-by out.
        clock = clock.addingTimeInterval(60)
        let arrived = await service.recordDeliveryArrived(count: 3, receivedAt: clock, updateReminderToSuggested: true)
        XCTAssertTrue(arrived)
        XCTAssertEqual(try repo.loadSupply().refillWorkflow?.phase, .idle)
        XCTAssertEqual(service.estimate?.estimatedSealedBottles, 3)
        XCTAssertEqual(service.estimate?.nightsLeft, 40)
        XCTAssertNotNil(client.requests["dosetap_dose2_alarm"])
    }

}
