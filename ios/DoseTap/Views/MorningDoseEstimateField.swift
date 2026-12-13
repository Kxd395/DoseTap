import DoseCore
import SwiftUI

struct MorningDoseEstimateField: View {
    let dose: Int
    @Binding var estimate: Date?
    var allowedRange: ClosedRange<Date>? = nil
    var referenceDose1Time: Date? = nil
    var clock: () -> Date = Date.init
    var isDraftingEstimate: Binding<Bool> = .constant(false)

    @State private var draft: Date?
    @State private var isEditing = false

    private var pickerRange: ClosedRange<Date> {
        if let allowedRange { return allowedRange }
        let now = clock()
        return now.addingTimeInterval(-24 * 3600)...now
    }

    private var defaultDraft: Date {
        let now = clock()
        if dose == 2, let d1 = referenceDose1Time {
            let suggested = d1.addingTimeInterval(165 * 60)
            if pickerRange.contains(suggested) { return suggested }
        }
        if let allowedRange {
            return min(allowedRange.upperBound, max(allowedRange.lowerBound, now))
        }
        return now
    }

    private var quickDose2Offsets: [(label: String, minutes: Int)] {
        [
            ("2h 45m", 165),
            ("3h", 180),
            ("3h 30m", 210),
            ("4h", 240)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isEditing {
                if dose == 2, let d1 = referenceDose1Time {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Quick pick after Dose 1")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(quickDose2Offsets, id: \.minutes) { option in
                                    let candidate = roundedToMinute(d1.addingTimeInterval(Double(option.minutes) * 60))
                                    let valid = pickerRange.contains(candidate)
                                    let selected = draft.map { abs($0.timeIntervalSince(candidate)) < 60 } ?? false
                                    Button {
                                        draft = candidate
                                        syncDraftFlag()
                                    } label: {
                                        VStack(spacing: 1) {
                                            Text(option.label)
                                                .font(.caption.weight(.semibold))
                                            Text(candidate.formatted(date: .omitted, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(selected ? .white.opacity(0.9) : .secondary)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(selected ? .accentColor : Color(.systemGray5))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .disabled(!valid)
                                }
                            }
                        }
                    }
                }

                DatePicker("Approximate Dose \(dose) time", selection: Binding(
                    get: { draft ?? defaultDraft },
                    set: {
                        draft = roundedToMinute($0)
                        syncDraftFlag()
                    }
                ), in: pickerRange, displayedComponents: [.date, .hourAndMinute])
                    .accessibilityIdentifier("morning-dose-\(dose)-estimate-picker")

                HStack(spacing: 10) {
                    Button("Use this estimate") {
                        guard let draft else { return }
                        estimate = roundedToMinute(draft)
                        isEditing = false
                        syncDraftFlag()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(draft == nil)
                    .accessibilityIdentifier("morning-dose-\(dose)-confirm-estimate")

                    Button("Cancel estimate") {
                        draft = nil
                        isEditing = false
                        syncDraftFlag()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if draft == nil {
                    Text("Adjust the time or tap a quick option above, then tap Use this estimate.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let estimate {
                HStack {
                    Label("Estimated: \(estimate.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.badge.checkmark")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                HStack(spacing: 10) {
                    Button("Change estimate") {
                        draft = estimate
                        isEditing = true
                        syncDraftFlag()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Clear estimated time", role: .destructive) {
                        self.estimate = nil
                        draft = nil
                        syncDraftFlag()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Button("Enter approximate time") {
                    draft = nil
                    isEditing = true
                    syncDraftFlag()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("morning-dose-\(dose)-enter-estimate")
                Text("Without an estimate, this dose stays unrecorded. You can still save your morning answers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { isDraftingEstimate.wrappedValue = false }
    }

    private func syncDraftFlag() {
        isDraftingEstimate.wrappedValue = isEditing && draft != nil
    }

    private func roundedToMinute(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
    }
}

struct MorningOutsideWindowEstimateConfirmation: View {
    @Binding var confirmed: Bool

    var body: some View {
        Group {
            Label("This estimate is outside the app’s Dose 2 window. Check that it reflects when you took the dose.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
            Toggle("Confirm outside-window estimate", isOn: $confirmed)
        }
    }
}
