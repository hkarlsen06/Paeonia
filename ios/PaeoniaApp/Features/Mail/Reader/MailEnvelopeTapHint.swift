import SwiftUI

/// A quiet tap shows how to open a waiting letter. Reduce Motion shows the action in words.
struct MailEnvelopeTapHint: ViewModifier {
    /// False once the envelope is opening.
    let isActive: Bool
    /// Where the fingertip lands, in the content's coordinates.
    let target: CGPoint

    @State private var presses = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private static let firstPressDelay: Duration = .seconds(1.5)
    nonisolated private static let fingerSize: CGFloat = 40

    func body(content: Content) -> some View {
        let isActive = isActive && !reduceMotion && scenePhase == .active
        let motion: CGFloat = isActive ? 1 : 0
        let fingerOrigin = CGPoint(x: target.x - Self.fingerSize * 0.12, y: target.y - Self.fingerSize * 0.08)
        return content
            .keyframeAnimator(initialValue: Press(), trigger: presses) { envelope, press in
                envelope
                    .scaleEffect(1 - (1 - press.envelopeScale) * motion)
                    .overlay(alignment: .topLeading) {
                        Self.finger()
                            .scaleEffect(1 - (1 - press.fingerScale) * motion, anchor: .topLeading)
                            .offset(x: press.approach * 14 * motion, y: press.approach * 18 * motion)
                            .offset(x: fingerOrigin.x, y: fingerOrigin.y)
                            .opacity(isActive ? press.fingerOpacity : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } keyframes: { _ in
                Self.pressKeyframes
            }
            .task(id: isActive) {
                guard isActive else { return }
                try? await Task.sleep(for: Self.firstPressDelay)
                guard !Task.isCancelled else { return }
                presses += 1
            }
    }

    /// The finger comes in, presses, and goes. The envelope dips under the press and springs back.
    @KeyframesBuilder<Press> nonisolated private static var pressKeyframes: some Keyframes<Press> {
        KeyframeTrack(\.fingerOpacity) {
            LinearKeyframe(1, duration: 0.25)
            LinearKeyframe(1, duration: 0.95)
            LinearKeyframe(0, duration: 0.4)
        }
        KeyframeTrack(\.approach) {
            CubicKeyframe(0, duration: 0.45)
            CubicKeyframe(0, duration: 0.7)
            CubicKeyframe(0.6, duration: 0.45)
        }
        KeyframeTrack(\.fingerScale) {
            LinearKeyframe(1, duration: 0.45)
            CubicKeyframe(0.86, duration: 0.15)
            SpringKeyframe(1, duration: 0.3, spring: .snappy)
        }
        KeyframeTrack(\.envelopeScale) {
            LinearKeyframe(1, duration: 0.45)
            CubicKeyframe(0.97, duration: 0.15)
            SpringKeyframe(1, duration: 0.5, spring: .bouncy)
        }
    }

    /// Pointing up and to the left, so its tip is the image's top leading corner.
    nonisolated private static func finger() -> some View {
        Image(systemName: "hand.point.up.left.fill")
            .font(.system(size: fingerSize))
            .foregroundStyle(.white)
            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 4, y: 2)
    }

    private struct Press {
        var fingerOpacity: Double = 0
        /// 1 is where the finger comes from, below and to the right of the target.
        var approach: CGFloat = 1
        var fingerScale: CGFloat = 1
        var envelopeScale: CGFloat = 1
    }
}
