import SwiftUI

/// Ends a history list whose next page did not load. A failed page is not asked
/// for again by itself, so this button is the way to try again.
struct GameHistoryRetryMoreRow: View {
    let message: LocalizedStringResource
    var identifier: String?
    let retry: () async -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await retry() }
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
            .accessibilityIdentifier(identifier ?? "")
        }
        .frame(maxWidth: .infinity)
    }
}
