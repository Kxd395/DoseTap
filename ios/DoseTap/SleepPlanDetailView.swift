import SwiftUI
import DoseCore

/// One explicit draft/save boundary for recurring wake times and work advisories.
struct SleepPlanDetailView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosingDay = false
    @State private var selectedDay: Int?
    @State private var draft = WorkWakeSchedule()
    @State private var loaded = false
    @State private var error: String?
    @State private var receipt = false
    @State private var legacyWarning: String?
    @State private var reviewedLegacy = false
    @State private var selectedDays: Set<Int> = []
    @State private var fillTime = Date()
    @State private var pausedWorkPlan: WorkWakeSchedule?
    private let repository = SessionRepository.shared
    private let weekdays = [2, 3, 4, 5, 6, 7, 1]
    private var zone: TimeZone { TimeZone(identifier: draft.timeZoneIdentifier) ?? .current }
    private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = zone; return value }

    var body: some View {
        ScrollViewReader { scroll in
            plannerList
                .sheet(isPresented: $choosingDay, onDismiss: {
                    guard let selectedDay else { return }
                    self.selectedDay = nil
                    scroll.scrollTo(selectedDay, anchor: .top)
                }) {
                    NavigationStack {
                        List(weekdays, id: \.self) { day in
                            Button(dayName(day)) {
                                selectedDay = day
                                choosingDay = false
                            }
                        }
                        .accessibilityIdentifier("weekly-day-list")
                        .navigationTitle("Go to day")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { choosingDay = false }
                            }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Group {
                            if typeSize.isAccessibilitySize {
                                // A compact menu can clip the later weekdays at larger sizes.
                                Button { choosingDay = true } label: {
                                    Label("Go to day", systemImage: "calendar")
                                }
                            } else {
                                Menu {
                                    ForEach(weekdays, id: \.self) { day in
                                        Button(dayName(day)) { scroll.scrollTo(day, anchor: .top) }
                                    }
                                } label: {
                                    Label("Go to day", systemImage: "calendar")
                                }
                            }
                        }
                        .disabled(!loaded)
                        .accessibilityIdentifier("weekly-day-menu")
                    }
                }
        }
        .environment(\.timeZone, zone)
        .navigationTitle("Weekly Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button(action: save) {
                Text("Save Schedule")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mint)
            .disabled(!loaded || !draft.isValid || (legacyWarning != nil && !reviewedLegacy))
            .accessibilityHint("Applies your weekly schedule changes.")
            .accessibilityIdentifier("weekly-save")
            .padding(8)
            .background(.regularMaterial)
        }
        .onAppear { if !loaded { load() } }
        .alert("Schedule saved", isPresented: $receipt) {
            Button("OK", role: .cancel) {}
        } message: { Text("Weekly wake times and work preferences saved. No medication or alarm was changed.") }
    }

    private var plannerList: some View {
        List {
            if loaded {
                Section("Wake date") {
                    Text("Choose the day you wake up. Monday applies to sleep ending on Monday, including sleep that began Sunday.")
                    Text("Times use \(draft.timeZoneIdentifier).").font(.caption)
                    if draft.timeZoneIdentifier != TimeZone.current.identifier {
                        Button("Use Current Timezone") { draft.timeZoneIdentifier = TimeZone.current.identifier }
                    }
                }
                workPreferences
                if let legacyWarning {
                    Section("Review existing settings") {
                        Text(legacyWarning)
                        if !reviewedLegacy { Text("Review existing settings before saving.").font(.caption) }
                        Toggle("Use the daily times below for work warnings", isOn: $reviewedLegacy)
                            .accessibilityIdentifier("weekly-review-legacy")
                    }
                }
                Section {
                    DisclosureGroup("Fill selected days") {
                        Text("A shortcut for this draft. Select days, apply a time, then Save Schedule.").font(.caption)
                        ForEach(weekdays, id: \.self) { day in
                            Toggle(dayName(day), isOn: Binding(get: { selectedDays.contains(day) }, set: {
                                if $0 { selectedDays.insert(day) } else { selectedDays.remove(day) }
                            })).accessibilityIdentifier("weekly-fill-\(day)")
                        }
                        DatePicker("Wake time to apply", selection: $fillTime, displayedComponents: .hourAndMinute)
                        Button("Apply to selected days") {
                            for day in selectedDays {
                                var value = entry(day); value.enabled = true
                                value.wakeByHour = calendar.component(.hour, from: fillTime)
                                value.wakeByMinute = calendar.component(.minute, from: fillTime)
                                update(value)
                            }
                            selectedDays.removeAll()
                        }.disabled(selectedDays.isEmpty)
                    }
                }
                ForEach(weekdays, id: \.self) { day in
                    Section(dayName(day)) {
                        Toggle("Required wake time", isOn: Binding(get: { entry(day).enabled }, set: {
                            var value = entry(day); value.enabled = $0; update(value)
                        })).accessibilityIdentifier("weekly-required-\(day)")
                            .id(day)
                        if entry(day).enabled {
                            DatePicker("Wake by", selection: Binding(get: {
                                time(entry(day).wakeByHour * 60 + entry(day).wakeByMinute)
                            }, set: {
                                var value = entry(day)
                                value.wakeByHour = calendar.component(.hour, from: $0)
                                value.wakeByMinute = calendar.component(.minute, from: $0); update(value)
                            }), displayedComponents: .hourAndMinute).accessibilityIdentifier("weekly-time-\(day)")
                        } else { Text("No required wake time").foregroundStyle(.secondary) }
                        if draft.workingWeekdays != nil { workDay(day) }
                    }
                }
                if draft.workingWeekdays != nil || !draft.exceptions.isEmpty {
                    workWarningPreferences
                }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("weekly-error")
                    Button("Reload saved schedule (discard draft)") { load() }
                }
            }
        }
    }

    private var workWarningPreferences: some View {
        Section("Work warning preferences") {
            Toggle("Show work timing warnings", isOn: Binding(get: {
                draft.workWarningsEnabled != false
            }, set: { draft.workWarningsEnabled = $0 }))
            .accessibilityIdentifier("weekly-work-warnings")
            if draft.workWarningsEnabled != false {
                Picker("Warning target", selection: $draft.target) {
                    ForEach(WorkWarningTarget.allCases, id: \.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("work-warning-target")
                if draft.target == .fixedCutoff {
                    DatePicker("Work-night cutoff", selection: Binding(get: { time(draft.cutoffMinutes) }, set: {
                        draft.cutoffMinutes = calendar.component(.hour, from: $0) * 60 + calendar.component(.minute, from: $0)
                    }), displayedComponents: .hourAndMinute)
                } else if draft.target == .wakeBuffer {
                    Stepper("My buffer: \(draft.bufferMinutes) minutes", value: $draft.bufferMinutes, in: 0...1440, step: 15)
                }
                Text("Uses the working days and required wake times above. These planning warnings do not change medication windows or set alarms.").font(.caption)
            }
            if !draft.exceptions.isEmpty {
                Text("\(draft.exceptions.count) dated exceptions take priority over the weekly plan.").font(.caption)
            }
        }
    }

    private var workPreferences: some View {
        Section {
            Toggle("Set working days", isOn: Binding(get: { draft.workingWeekdays != nil }, set: setWorkEnabled))
                .accessibilityIdentifier("weekly-work-known")
            if draft.workingWeekdays != nil {
                Toggle("Use in Morning Check-In", isOn: Binding(get: {
                    draft.useForMorningCheckIn == true
                }, set: { draft.useForMorningCheckIn = $0 }))
                .accessibilityIdentifier("weekly-morning-plan")
                if draft.useForMorningCheckIn == true {
                    Toggle("Show work block transitions", isOn: Binding(get: {
                        draft.showWorkBlockTransitions != false
                    }, set: { draft.showWorkBlockTransitions = $0 }))
                    .accessibilityIdentifier("weekly-transitions")
                    if draft.showWorkBlockTransitions != false {
                        Text("The first shift starts a block. The first day or night off ends it.")
                            .font(.footnote)
                    }
                    ForEach(weekdays, id: \.self) { day in
                        if let phase = draft.usualWorkPhase(on: day) {
                            Toggle(isOn: workingDay(day)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dayName(day)).font(.body)
                                    Text(NightType(phase: phase).displayText).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityHint("Choose whether a shift starts on this day.")
                            .accessibilityIdentifier("weekly-phase-\(day)")
                        }
                    }
                }
            }
        } header: {
            Label("Work schedule", systemImage: "briefcase")
        } footer: {
            Text(draft.workingWeekdays == nil
                 ? "Optional. Leave this off to answer each check-in yourself."
                 : "Turn on the days your shifts start. Use the calendar button to jump to a day and add optional hours. Changes in a check-in apply to that entry only.")
        }
    }

    private func setWorkEnabled(_ enabled: Bool) {
        if enabled {
            draft.workingWeekdays = pausedWorkPlan?.workingWeekdays ?? []
            draft.shiftHours = pausedWorkPlan?.shiftHours
            draft.workdayDemands = pausedWorkPlan?.workdayDemands
            draft.useForMorningCheckIn = pausedWorkPlan?.useForMorningCheckIn
            if pausedWorkPlan == nil && draft.workWarningsEnabled == nil && draft.exceptions.isEmpty {
                // Choosing a check-in schedule alone should not introduce nighttime prompts.
                draft.workWarningsEnabled = false
            }
        } else {
            pausedWorkPlan = draft
            draft.workingWeekdays = nil
            draft.useForMorningCheckIn = nil
            draft.shiftHours = nil
            draft.workdayDemands = nil
        }
    }

    private func workingDay(_ day: Int) -> Binding<Bool> {
        Binding(get: { draft.workingWeekdays?.contains(day) == true }, set: {
            draft.workdayDemands?[day] = nil
            if $0 { draft.workingWeekdays?.insert(day) }
            else {
                draft.workingWeekdays?.remove(day)
                draft.shiftHours?[day] = nil
            }
        })
    }

    @ViewBuilder
    private func workDay(_ day: Int) -> some View {
        let isWorking = draft.workingWeekdays?.contains(day) == true
        Toggle("Work Day/Night", isOn: workingDay(day))
            .accessibilityLabel("\(dayName(day)), Work Day/Night")
            .accessibilityIdentifier("weekly-work-\(day)")
        if draft.useForMorningCheckIn == true {
            Picker("Plans after waking", selection: Binding<NextDayDemand?>(
                get: { draft.workdayDemands?[day] }, set: {
                    if draft.workdayDemands == nil { draft.workdayDemands = [:] }
                    draft.workdayDemands?[day] = $0
                }
            )) {
                Text("Use schedule").tag(NextDayDemand?.none)
                ForEach(NextDayDemand.allCases.filter { isWorking ? $0 != .offDay : ![.shift12h, .shift13h].contains($0) }, id: \.self) { choice in
                    Text(choice == .unsure ? "Leave blank" : choice.displayText).tag(Optional(choice))
                }
            }
            .accessibilityIdentifier("weekly-demand-\(day)")
        }
        if isWorking {
            Toggle("Add shift hours", isOn: Binding(get: { draft.shiftHours?[day] != nil }, set: { enabled in
                if enabled {
                    if draft.shiftHours == nil { draft.shiftHours = [:] }
                    draft.shiftHours?[day] = PlannedShiftHours(startMinutes: 9 * 60, endMinutes: 17 * 60)
                } else { draft.shiftHours?[day] = nil }
            })).accessibilityIdentifier("weekly-hours-\(day)")
            if let hours = draft.shiftHours?[day] {
                DatePicker("Shift starts", selection: shiftClock(day, \.startMinutes), displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("weekly-start-\(day)")
                DatePicker(hours.endsNextDay ? "Ends next day" : "Shift ends",
                           selection: shiftClock(day, \.endMinutes), displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("weekly-end-\(day)")
                if !hours.isValid {
                    Text("Choose different start and end times.").foregroundStyle(.red)
                } else if let working = draft.workingWeekdays, working.count > 1 {
                    Button("Use these hours for all workdays") {
                        for weekday in working { draft.shiftHours?[weekday] = hours }
                    }
                    .accessibilityIdentifier("weekly-copy-\(day)")
                }
            }
        }
    }

    private func shiftClock(_ day: Int, _ key: WritableKeyPath<PlannedShiftHours, Int>) -> Binding<Date> {
        Binding(get: { time(draft.shiftHours?[day]?[keyPath: key] ?? 0) }, set: { date in
            draft.shiftHours?[day]?[keyPath: key] = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        })
    }

    private func entry(_ day: Int) -> TypicalWeekEntry { draft.weeklySchedule!.entry(for: day) }
    private func update(_ value: TypicalWeekEntry) {
        guard let index = draft.weeklySchedule?.entries.firstIndex(where: { $0.weekdayIndex == value.weekdayIndex }) else { return }
        draft.weeklySchedule?.entries[index] = value
    }
    private func dayName(_ day: Int) -> String { Calendar.current.weekdaySymbols[day - 1] }
    private func time(_ minutes: Int) -> Date {
        calendar.date(from: DateComponents(year: 2020, month: 1, day: 15, hour: minutes / 60, minute: minutes % 60)) ?? Date()
    }
    private func load() {
        do {
            var saved = try repository.workWakeSchedule()
            legacyWarning = nil; reviewedLegacy = false
            if saved.weeklySchedule == nil {
                saved.weeklySchedule = SleepPlanStore.shared.schedule
                if saved.workingWeekdays != nil {
                    legacyWarning = "The previous work warning used \(String(format: "%02d:%02d", saved.wakeMinutes / 60, saved.wakeMinutes % 60)) in \(saved.timeZoneIdentifier). Review the daily planner times below before combining them. No settings have changed yet."
                } else { saved.timeZoneIdentifier = TimeZone.current.identifier }
            }
            guard saved.isValid else { throw CocoaError(.coderReadCorrupt) }
            draft = saved; loaded = true; error = nil; selectedDays.removeAll()
            pausedWorkPlan = nil
            fillTime = time(7 * 60)
        } catch {
            loaded = false
            self.error = "The saved schedule could not be read. Saving is disabled. Reload to try again; your saved settings have not been changed."
        }
    }
    private func save() {
        guard loaded, legacyWarning == nil || reviewedLegacy else { return }
        let result = repository.saveWorkWakeSchedule(draft)
        guard result.isCommitted else {
            error = "Your changes were not saved. Retry, or reload if the schedule changed elsewhere. \(result.failure?.detail ?? "")"
            return
        }
        // Read back the new revision before another edit can be submitted.
        load()
        if loaded { receipt = true }
        else { error = "The schedule was saved, but could not be reloaded. Reload before making further changes." }
    }
}

struct TimePickerSheetRow: View {
    let title: String
    @Binding var selection: Date
    var accessibilityLabel: String?
    @State private var showPicker = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Button {
                showPicker = true
            } label: {
                Text(selection, style: .time)
                    .foregroundColor(.primary)
            }
            .accessibilityLabel(accessibilityLabel ?? title)
        }
        .sheet(isPresented: $showPicker) {
            NavigationView {
                DatePicker(
                    title,
                    selection: $selection,
                    displayedComponents: [.hourAndMinute]
                )
                .datePickerStyle(.wheel)
                .labelsHidden()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            showPicker = false
                        }
                    }
                }
            }
            .nightModePresentation()
        }
    }
}
