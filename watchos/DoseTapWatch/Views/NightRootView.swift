import SwiftUI
import DoseCore

struct NightRootView: View {
    @Bindable var model: WatchNightModel
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if isLuminanceReduced {
                reducedLuminanceSummary
            } else {
                TabView {
                    nightPrimaryPage
                    NightLogView(model: model)
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
        .sheet(item: $model.presentedSheet) { route in
            sheetContent(for: route)
        }
    }

    private var reducedLuminanceSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            NightStatusHeader(model: model)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }

    private var nightPrimaryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                NightStatusHeader(model: model)
                    .padding(.bottom, 10)

                BathroomQuickLogTile(
                    model: model,
                    deepNight: model.snapshot?.nightModeActive ?? false
                )
                .containerRelativeFrame(.vertical, alignment: .top) { height, _ in
                    max(WatchNightTheme.tileMinHeight, height * 0.34)
                }

                if let banner = model.activeUndoBanner {
                    UndoBar(banner: banner) {
                        model.undoRecentSleepEvent()
                    }
                    .padding(.top, 8)
                }

                Spacer()
                    .frame(height: WatchNightTheme.sectionGap)

                TimelineView(.everyMinute) { timeline in
                    DoseControlSection(
                        presentation: model.presentation(at: timeline.date),
                        model: model
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 16)
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }

    @ViewBuilder
    private func sheetContent(for route: WatchSheetRoute) -> some View {
        switch route {
        case .review(let review):
            let dismissReview: () -> Void = {
                if model.presentedSheet == .review(review) { model.presentedSheet = nil }
            }
            switch review.action {
            case .dose1:
                Dose1ConfirmView(model: model, review: review, onDismiss: dismissReview)
            case .dose2:
                Dose2ConfirmView(model: model, review: review, onDismiss: dismissReview)
            case .skip(let isClosed):
                SkipConfirmView(model: model, review: review, isClosedPhase: isClosed,
                                closesAt: review.closesAt, onDismiss: dismissReview)
            }
        case .commandStatus:
            NavigationStack {
                if let live = model.live {
                    CommandResultView(
                        state: live,
                        onDone: {
                            model.clearLiveCommandState()
                            model.presentedSheet = nil
                        },
                        onReviewAgain: nil
                    )
                    .navigationTitle("DoseTap")
                    .navigationBarTitleDisplayMode(.inline)
                } else {
                    Button("Done") {
                        model.presentedSheet = nil
                    }
                }
            }
            .interactiveDismissDisabled(true)
        }
    }
}
