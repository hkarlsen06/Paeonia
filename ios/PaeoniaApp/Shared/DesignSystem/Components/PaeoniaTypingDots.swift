import SwiftUI

/// The same writing signal in a conversation, a game and the partner pill.
/// The parent supplies the spoken status. Removing the animated dots also
/// removes their repeating animations when the screen goes quiet.
package struct PaeoniaTypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric private var diameter: CGFloat

    package init(diameter: CGFloat = 5) {
        _diameter = ScaledMetric(wrappedValue: diameter, relativeTo: .caption)
    }

    package var body: some View {
        HStack(spacing: diameter * 0.6) {
            ForEach(0..<3, id: \.self) { index in
                dot(index)
                    .frame(width: diameter, height: diameter)
            }
        }
        .foregroundStyle(.paeoniaTextSecondary)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func dot(_ index: Int) -> some View {
        if reduceMotion || scenePhase != .active {
            Circle()
        } else {
            Pulse(index: index)
        }
    }

    private struct Pulse: View {
        let index: Int
        @State private var raised = false

        var body: some View {
            let beat = PaeoniaMotion.standardCurve(duration: 0.5)
                .repeatForever(autoreverses: true)
                .delay(Double(index) * 0.15)
            Circle()
                .animation(beat) { dot in
                    dot.scaleEffect(raised ? 1 : 0.65)
                        .opacity(raised ? 1 : 0.4)
                }
                .onAppear { raised = true }
        }
    }
}
