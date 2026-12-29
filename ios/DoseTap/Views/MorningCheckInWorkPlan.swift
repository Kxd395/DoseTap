import SwiftUI
import DoseCore

struct MorningCheckInNightContextSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel
    @State private var editingPlan = false
    @State private var editingHours = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Day/Night Context")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            MorningCheckInSectionCard(title: viewModel.morningWorkPlan == nil ? "Day/Night Type" : "Work schedule",
                                      icon: "calendar.badge.clock") {
                if let plan = viewModel.displayedWorkPlan {
                    planSummary(plan)
                    Button(editingPlan ? "Done editing" : "Change for this check-in") { editingPlan.toggle() }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("morning-edit-work-plan")
                    if editingPlan && viewModel.usingWorkPlan && (plan.phase == .between || plan.phase == .entering) {
                        Button(plan.hours == nil ? "Add hours for this shift" : "Change hours for this shift") {
                            editingHours = true
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("morning-edit-work-hours")
                        .sheet(isPresented: $editingHours) {
                            MorningShiftHoursEditor(plan: plan, apply: viewModel.changePlannedHours)
                                .nightModePresentation()
                        }
                    }
                } else if viewModel.workPlanUnavailable {
                    Text("Your schedule couldn't be loaded. Choose a type here or leave it blank.")
                        .font(.footnote)
                }
                if viewModel.morningWorkPlan == nil || editingPlan {
                    dayTypeEditor
                }
            }

            MorningCheckInSectionCard(title: "How Did You Wake?", icon: "alarm") {
                OptionGrid(
                    options: WakeType.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.wakeType)
                )
            }

            if viewModel.morningWorkPlan == nil || editingPlan {
                MorningCheckInSectionCard(title: "Plans After Waking", icon: "briefcase") {
                    OptionGrid(options: NextDayDemand.allCases, selection: Binding(
                        get: { viewModel.nextDayDemand },
                        set: { if let demand = $0 { viewModel.selectDemand(demand) } }
                    ))
                }
            }

            MorningCheckInSectionCard(title: "What Woke You For Dose 2?", icon: "moon.stars") {
                NightOutcomeButton(sessionDate: viewModel.sessionDate, accessibilityID: "morning-dose2-wake-review")
                Text("Review the answer saved with Dose 2, or add it if you left it unanswered. This is separate from your final morning awakening.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            MorningCheckInSectionCard(title: "Back To Sleep After Dose 2", icon: "bed.double") {
                OptionGrid(
                    options: BackToSleepDuration.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.backToSleepDuration)
                )
            }
        }
    }

    private func planSummary(_ plan: MorningWorkPlan) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(plan.dateLabel).font(.subheadline)
            Text(viewModel.nightType == .unsure ? "No work details" : viewModel.nightType.displayText)
                .font(.headline)
                .accessibilityIdentifier("morning-work-type")
            if viewModel.usingWorkPlan, let hours = plan.hoursLabel {
                Text(hours).font(.subheadline).accessibilityIdentifier("morning-work-hours")
            }
            if viewModel.nextDayDemand != .unsure && viewModel.nextDayDemand.displayText != viewModel.nightType.displayText {
                Text(viewModel.nextDayDemand.displayText).font(.subheadline)
            }
            Text(viewModel.usingWorkPlan && !viewModel.didOverrideDemand && viewModel.oneTimeShiftHours == nil
                 ? (plan.usesException ? "Based on your dated work schedule" : "From Weekly Schedule")
                 : "Changed for this check-in only")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var dayTypeEditor: some View {
        OptionGrid(options: NightType.allCases, selection: Binding(
            get: { viewModel.nightType },
            set: { if let type = $0 { viewModel.selectDayType(type) } }
        ))
        if viewModel.nightType != .workNight && viewModel.nightType != .transitionIntoWorkBlock {
            Toggle("First day or night off after a work block", isOn: Binding(
                get: { viewModel.firstNightOffAfterWorkBlock },
                set: { viewModel.setFirstOff($0) }
            ))
            .accessibilityIdentifier("morning-first-off")
        }
        if viewModel.morningWorkPlan != nil {
            if !viewModel.usingWorkPlan || viewModel.didOverrideDemand || viewModel.oneTimeShiftHours != nil {
                Button("Use saved plan") { viewModel.applyWorkPlan() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("morning-restore-work-plan")
            }
            Button("Leave work details blank") { viewModel.clearWorkChoice() }
                .frame(minHeight: 44)
                .accessibilityIdentifier("morning-skip-work-plan")
        }
    }
}

private struct MorningShiftHoursEditor: View {
    let plan: MorningWorkPlan
    let apply: (PlannedShiftHours) -> Void
    @State private var draft: PlannedShiftHours
    @Environment(\.dismiss) private var dismiss

    init(plan: MorningWorkPlan, apply: @escaping (PlannedShiftHours) -> Void) {
        self.plan = plan
        self.apply = apply
        _draft = State(initialValue: plan.hours ?? PlannedShiftHours(startMinutes: 540, endMinutes: 1020))
    }

    var body: some View {
        let canApply = plan.withShiftHours(draft)?.shiftInterval != nil
        NavigationStack {
            Form {
                Section {
                    DatePicker("Shift starts", selection: clock(\.startMinutes), displayedComponents: .hourAndMinute)
                    DatePicker(draft.endsNextDay ? "Ends next day" : "Shift ends",
                               selection: clock(\.endMinutes), displayedComponents: .hourAndMinute)
                } header: {
                    Text(plan.dateLabel)
                } footer: {
                    Text(canApply ? "Only this check-in changes. Your weekly schedule and alarms stay the same."
                         : "Choose two different times that occur once on these dates.")
                }
            }
            .environment(\.timeZone, TimeZone(identifier: plan.timeZoneIdentifier) ?? .current)
            .navigationTitle("Planned shift")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        apply(draft)
                        dismiss()
                    }.disabled(!canApply)
                }
            }
        }
    }

    private func clock(_ key: WritableKeyPath<PlannedShiftHours, Int>) -> Binding<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: plan.timeZoneIdentifier) ?? .current
        return Binding(get: {
            let value = draft[keyPath: key]
            return calendar.date(from: DateComponents(year: 2020, month: 1, day: 15, hour: value / 60, minute: value % 60)) ?? Date()
        }, set: { date in
            draft[keyPath: key] = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        })
    }
}

private extension MorningWorkPlan {
    var dateLabel: String {
        guard let day = WorkContextDocument.day(wakeDate, zone: timeZoneIdentifier),
              let zone = TimeZone(identifier: timeZoneIdentifier) else { return wakeDate }
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMd")
        return formatter.string(from: day) + (zone == .current ? "" : " · \(timeZoneIdentifier)")
    }

    var hoursLabel: String? {
        guard let hours else { return nil }
        guard let interval = shiftInterval else { return "Check shift times for the clock change." }
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier)
        formatter.timeStyle = .short
        let times = "\(formatter.string(from: interval.start)) to \(formatter.string(from: interval.end))"
        return hours.endsNextDay ? "\(times) next day" : times
    }
}
