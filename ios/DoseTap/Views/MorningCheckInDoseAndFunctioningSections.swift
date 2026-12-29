//
//  MorningCheckInDoseAndFunctioningSections.swift
//  DoseTap
//

import SwiftUI
import DoseCore

struct MorningCheckInQuickModeSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        VStack(spacing: 20) {
            MorningCheckInSectionCard(title: "Sleep Quality", icon: "star.fill") {
                MorningCheckInSleepQualityPicker(value: $viewModel.sleepQuality)
            }

            MorningCheckInSectionCard(title: "How Rested Do You Feel?", icon: "battery.100") {
                MorningCheckInRestedPicker(viewModel: viewModel)
            }

            MorningCheckInSectionCard(title: "Morning Grogginess", icon: "cloud.sun.fill") {
                MorningCheckInGrogginessPicker(viewModel: viewModel)
            }
        }
    }
}

struct MorningCheckInRestedPicker: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        // A five-segment UISegmentedControl clips "Moderately" on a phone.
        // Fit the complete labels, with a single column when space is tight.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { options(compact: true) }
            VStack(spacing: 4) { options(compact: false) }
        }
        .padding(3)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rested")
    }

    private func options(compact: Bool) -> some View {
        ForEach(RestedLevel.allCases, id: \.self) { level in
            let selected = viewModel.feelRested == level
            Button {
                viewModel.feelRested = level
            } label: {
                HStack(spacing: 5) {
                    if !compact {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                    }
                    Text(level.rawValue)
                        .font(compact ? .caption : .body)
                        .fontWeight(selected ? .bold : .regular)
                        .fixedSize(horizontal: compact, vertical: true)
                }
                .padding(.horizontal, compact ? 4 : 10)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: compact ? .center : .leading)
                .background(selected ? Color(.systemBackground) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(level.rawValue)
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("morning-rested-\(level.rawValue)")
        }
    }
}

struct MorningCheckInGrogginessPicker: View {
    @ObservedObject var viewModel: MorningCheckInViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                 count: dynamicTypeSize.isAccessibilitySize ? 1 : GrogginessLevel.allCases.count), spacing: 12) {
            ForEach(GrogginessLevel.allCases, id: \.self) { level in
                Button {
                    viewModel.grogginess = level
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: level.icon)
                            .font(.title2)
                            .accessibilityHidden(true)
                        Text(level.rawValue)
                            .font(.caption2)
                        QuestionnaireSelectionMark(isSelected: viewModel.grogginess == level)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(viewModel.grogginess == level ? Color.orange.opacity(0.2) : Color.clear)
                    .foregroundColor(viewModel.grogginess == level ? .primary : .secondary)
                    .cornerRadius(8)
                }
                .accessibilityLabel(Text("Grogginess: \(level.rawValue)"))
                .accessibilityValue(viewModel.grogginess == level ? "Selected" : "Not selected")
                .accessibilityAddTraits(viewModel.grogginess == level ? .isSelected : [])
                .accessibilityIdentifier("morning-grogginess-\(level.rawValue)")
            }
        }
    }
}

struct MorningCheckInSleepQualityPicker: View {
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                FractionalStarRow(value: value)

                Spacer(minLength: 12)

                Text("\(AppFormatters.compactRating(value))/5")
                    .font(.headline.monospacedDigit())
                    .foregroundColor(.primary)
            }

            Slider(
                value: Binding(
                    get: { value },
                    set: { value = Self.normalized($0) }
                ),
                in: 1...5,
                step: 0.25
            )
            .tint(.yellow)
            .accessibilityLabel("Sleep quality")
            .accessibilityValue("\(AppFormatters.compactRating(value)) out of 5")
        }
        .padding(.vertical, 8)
    }

    private static func normalized(_ rawValue: Double) -> Double {
        min(5, max(1, (rawValue * 4).rounded() / 4))
    }
}

private struct FractionalStarRow: View {
    let value: Double

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<5, id: \.self) { index in
                FractionalStar(fill: min(1, max(0, value - Double(index))))
            }
        }
    }
}

private struct FractionalStar: View {
    let fill: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Image(systemName: "star")
                .foregroundColor(.gray.opacity(0.3))

            GeometryReader { proxy in
                Image(systemName: "star.fill")
                    .foregroundColor(.yellow)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                    .clipped()
                    .frame(width: proxy.size.width * fill, alignment: .leading)
                    .clipped()
            }
        }
        .font(.title2)
        .frame(width: 28, height: 28)
    }
}

struct MorningCheckInDoseReconciliationSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        MorningDoseAuditCard(viewModel: viewModel)
    }
}

struct MorningCheckInMorningFunctioningSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        VStack(spacing: 16) {
            Text("Morning Functioning")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            MorningCheckInSectionCard(title: "Sleep Inertia", icon: "timer") {
                OptionGrid(
                    options: SleepInertiaDuration.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.sleepInertiaDuration)
                )
            }

            MorningCheckInSectionCard(title: "Mental Clarity", icon: "lightbulb.max.fill") {
                MorningCheckInScoreSlider(
                    value: $viewModel.mentalClarity,
                    questionLabel: "Mental clarity",
                    accessibilityID: "morning-mental-clarity",
                    range: 1...5,
                    accentColor: .yellow,
                    lowLabel: "Foggy",
                    highLabel: "Clear",
                    showsQuestionLabel: false
                )
            }

            MorningCheckInSectionCard(title: "Mood", icon: "face.smiling") {
                OptionGrid(
                    options: MoodLevel.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.mood)
                )
            }

            MorningCheckInSectionCard(title: "Anxiety", icon: "heart.text.square") {
                OptionGrid(
                    options: AnxietyLevel.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.anxietyLevel)
                )
            }

            MorningCheckInSectionCard(title: "Stress Level", icon: "brain.head.profile") {
                StressSlider(value: $viewModel.stressLevel)
            }

            if viewModel.stressLevel != nil || !viewModel.stressDrivers.isEmpty || viewModel.stressProgression != nil || !viewModel.stressNotes.isEmpty {
                MorningCheckInSectionCard(title: "Current Stressors", icon: "exclamationmark.triangle") {
                    MultiSelectGrid(
                        options: PreSleepLogAnswers.StressDriver.allCases,
                        selections: $viewModel.stressDrivers
                    )
                }

                MorningCheckInSectionCard(title: "Stress Trend Since Bedtime", icon: "chart.line.uptrend.xyaxis") {
                    OptionGrid(
                        options: PreSleepLogAnswers.StressProgression.allCases,
                        selection: Binding(
                            get: { viewModel.stressProgression },
                            set: { viewModel.stressProgression = $0 }
                        )
                    )
                }

                MorningCheckInSectionCard(title: "Stress Notes", icon: "square.and.pencil") {
                    TextField(
                        "What is driving it, what helped, or what worsened overnight?",
                        text: $viewModel.stressNotes,
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                }
            }

            MorningCheckInSectionCard(title: "Readiness For The Day", icon: "figure.walk") {
                MorningCheckInScoreSlider(
                    value: $viewModel.readinessForDay,
                    questionLabel: "Readiness for the day",
                    accessibilityID: "morning-readiness-for-day",
                    range: 1...5,
                    accentColor: .green,
                    lowLabel: "Barely",
                    highLabel: "Ready",
                    showsQuestionLabel: false
                )
            }

            MorningCheckInSectionCard(title: "Dream Recall", icon: "sparkles") {
                OptionGrid(
                    options: DreamRecallType.allCases,
                    selection: morningCheckInOptionalBinding(viewModel, \.dreamRecall)
                )
            }
        }
    }
}
