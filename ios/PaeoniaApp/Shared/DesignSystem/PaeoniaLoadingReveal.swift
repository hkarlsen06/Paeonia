import SwiftUI

extension View {
    /// Reserves the loaded size. Artwork arrives at its final position, even if its
    /// parent changed shape while loading. Text can show its redacted lines meanwhile.
    func paeoniaLoadingReveal(
        _ isLoading: Bool, delay: TimeInterval = 0, showsTextPlaceholder: Bool = false
    ) -> some View {
        modifier(PaeoniaLoadingReveal(isLoading: isLoading, delay: delay, showsTextPlaceholder: showsTextPlaceholder))
    }
}

private struct PaeoniaLoadingReveal: ViewModifier {
    let isLoading: Bool
    let delay: TimeInterval
    let showsTextPlaceholder: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if showsTextPlaceholder {
            // Keep a single label. An outgoing placeholder and a blurred incoming
            // label used to paint on top of each other during the reveal.
            content
                .redacted(reason: isLoading ? .placeholder : [])
                .accessibilityHidden(true, isEnabled: isLoading)
                .allowsHitTesting(!isLoading)
                .contentTransition(.opacity)
                .animation(reveal, value: isLoading)
        } else {
            ZStack {
                if isLoading {
                    content.hidden()
                } else {
                    content.transition(.asymmetric(insertion: insertion, removal: .identity))
                }
            }
            .animation(reveal, value: isLoading)
        }
    }

    private var reveal: Animation {
        reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.loadingReveal.delay(delay)
    }

    private var insertion: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(BlurReplaceTransition(configuration: .upUp))
    }
}

/// Keep fast reads visually quiet. A longer wait shows the shape of the arriving screen.
/// VoiceOver gets one loading label even when the placeholder has several rows.
struct PaeoniaLoadingState<Placeholder: View>: View {
    @ViewBuilder let placeholder: Placeholder
    @State private var isVisible = false

    var body: some View {
        placeholder
            .allowsHitTesting(false)
            .animation(PaeoniaMotion.buttonPress) { $0.opacity(isVisible ? 1 : 0) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.commonLoading))
            .task {
                try? await Task.sleep(for: .seconds(PaeoniaMotion.motionFast))
                guard !Task.isCancelled else { return }
                isVisible = true
            }
    }
}

/// A stand-in for a line of unknown text. Its size reveals nothing about a partner's content.
struct PaeoniaSkeletonLine: View {
    var width: CGFloat
    var height: CGFloat = PaeoniaSpacing.space12

    var body: some View {
        Capsule()
            .fill(Color.paeoniaTextPrimary.paeoniaShade(.subtle))
            .frame(maxWidth: width)
            .frame(height: height)
            .accessibilityHidden(true)
    }
}
