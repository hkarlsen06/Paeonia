import SwiftUI

/// What a square shows while a drawing is not on the phone: a spinner while it
/// downloads, or the failed download and its Try again button.
struct GameDrawingPlaceholder: View {
    let loadFailed: Bool
    let retry: () -> Void

    var body: some View {
        if loadFailed {
            ViewThatFits(in: .vertical) {
                failure.fixedSize(horizontal: false, vertical: true)
                ScrollView { failure }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            GameLoadingIndicator()
                .accessibilityLabel(Text(.gamesDrawingLoading))
        }
    }

    private var failure: some View {
        PaeoniaEmptyStateView(
            title: .gamesNoticeDrawingUnavailableTitle,
            message: .gamesNoticeDrawingUnavailableMessage,
            systemImage: "exclamationmark.circle"
        ) {
            Button(action: retry) {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
        .padding(PaeoniaSpacing.space16)
    }
}
