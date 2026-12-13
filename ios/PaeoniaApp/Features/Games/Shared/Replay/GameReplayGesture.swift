import SwiftUI

/// A scroll must never skip the drawing. Recognize a stationary hold first, then
/// follow the same finger until it lifts. Gesture state resets on cancellation too.
struct GameReplayGesture: ViewModifier {
    let isEnabled: Bool
    let isFastForwarding: Bool
    let setFastForward: (Bool) -> Void
    var onTap: (() -> Void)?
    @GestureState private var isHolding = false
    @State private var ownsFastForward = false

    func body(content: Content) -> some View {
        Group {
            if let onTap {
                content.simultaneousGesture(
                    hold.exclusively(before: TapGesture()).onEnded { gesture in
                        if case .second = gesture { onTap() }
                    },
                    isEnabled: isEnabled
                )
            } else {
                content.simultaneousGesture(hold, isEnabled: isEnabled)
            }
        }
        .onChange(of: isHolding && isEnabled) { _, active in
            if active {
                // Leave a speed chosen through the accessibility action alone.
                guard !isFastForwarding else { return }
                ownsFastForward = true
                setFastForward(true)
            } else {
                release()
            }
        }
        .onDisappear(perform: release)
    }

    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.2, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isHolding) { value, held, _ in
                if case .second(true, _) = value { held = true }
            }
    }

    private func release() {
        guard ownsFastForward else { return }
        ownsFastForward = false
        setFastForward(false)
    }
}
