import SwiftUI
import DoseCore

@MainActor
struct MorningDoseHistoryReviewSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel
    @StateObject private var model: DashboardAnalyticsModel
    @State private var loaded = false
    @State private var reviewObservation: DashboardNightAggregate?

    init(viewModel: MorningCheckInViewModel) {
        self.viewModel = viewModel
        let local = DashboardProviderQueries(healthEnabled: { false }, whoopEnabled: { false }, whoopConnected: { false },
            prepareHealth: { .unavailable }, healthHistory: { _ in throw CancellationError() },
            whoopHistory: { _, _ in throw CancellationError() })
        let reader = DashboardAnalyticsModel(providerQueries: local); reader.selectedRange = .all
        _model = StateObject(wrappedValue: reader)
    }

    private var night: DashboardNightAggregate? {
        model.nights.first { $0.sessionID == viewModel.sessionId && $0.sessionDate == viewModel.sessionDate }
    }

    static func offersUnresolvedReview(_ night: DashboardNightAggregate) -> Bool {
        !night.identityNeedsReview && night.dosePattern.pattern != .needsReview && !night.dosePattern.countComplete
            && night.dosePattern.reportedCount == 1 && night.dose1Time != nil && night.dose2Time == nil && !night.dose2Skipped
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.hasCommittedDoseReconciliation {
                Text("Medication choices will not be reapplied. Retrying saves only your morning answers. Use History for further medication corrections.")
                    .font(.footnote)
                    .accessibilityIdentifier("morning-medication-review-saved")
            } else if viewModel.doseReviewUnavailable {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Dose records unavailable", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text("We couldn’t verify this night’s records. Your other answers are still here.")
                        .font(.footnote)
                    Button("Retry dose review") { viewModel.retryDoseReview() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("morning-retry-dose-review")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if loaded, model.doseReviewReadReady, let night,
                      night.dosePattern.countComplete && night.dosePattern.pattern != .needsReview
                      && !viewModel.reconcileDose1Taken && viewModel.dose2Reconciliation == .leaveAsIs {
                Text("\(night.dosePattern.pattern.label). The complete count was already reported; these morning answers do not add administrations. Use History to enter an actual missing occurrence or correct medication records.")
                    .font(.footnote)
                    .accessibilityIdentifier("morning-dose-count-already-reported")
            } else {
                // Render the dose audit card immediately without blocking on the 730-day dashboard refresh.
                MorningCheckInDoseReconciliationSection(viewModel: viewModel)
            }

            if !viewModel.hasCommittedDoseReconciliation && !viewModel.doseReviewUnavailable {
                MorningDoseReasonSection(viewModel: viewModel)
            }

            if !viewModel.doseReviewUnavailable, loaded, !model.doseReviewReadReady {
                HStack {
                    Text(model.errorMessage ?? "Dashboard dose reports could not be read.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { Task { await reload() } }
                        .font(.caption)
                }
            } else if !viewModel.doseReviewUnavailable, loaded, let night, Self.offersUnresolvedReview(night) {
                // Keep the separate dashboard-only count annotation tucked behind a disclosure
                // so it never competes with recording actual doses above.
                DisclosureGroup("Optional dashboard count note") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("If you only want to annotate this night's reported count for Dashboard without changing dose records, you can record that separately.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Review unresolved dose history") { reviewObservation = night }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("morning-dose-history-review")
                    }
                    .padding(.top, 4)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .task(id: viewModel.sessionId) { await reload() }
        .onReceive(SessionRepository.shared.sessionDidChange) { _ in
            Task { await reload() }
        }
        .sheet(item: $reviewObservation) { DosePatternReviewSheet(model: model, night: $0, unansweredOnly: true).nightModePresentation() }
    }

    private func reload() async {
        await model.performRefresh(days: 730, includeProviders: false)
        loaded = true
    }
}
