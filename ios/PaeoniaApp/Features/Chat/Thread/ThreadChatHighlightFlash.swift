import SwiftUI

/// The tint on a row a quote jumped to. It fades in, holds and fades out by itself from the
/// moment it appears. The chat list hands a row its highlight by reconfiguring the cell, and a
/// tint animated with `.animation(_:value:)` cut in and out there in a recording. Reduce
/// Motion keeps the fade, because nothing moves.
struct ThreadChatHighlightFlash: View {
    /// How long the row stays marked. The flash has faded out before the mark goes.
    static let duration: Duration = .seconds(1.6)

    @State private var isLit = false

    var body: some View {
        Color.paeoniaAccentPrimary
            .opacity(isLit ? 0.14 : 0)
            .task {
                withAnimation(PaeoniaMotion.stateChange) { isLit = true }
                try? await Task.sleep(for: Self.duration - .seconds(PaeoniaMotion.motionDefault + 0.1))
                withAnimation(PaeoniaMotion.stateChange) { isLit = false }
            }
    }
}
