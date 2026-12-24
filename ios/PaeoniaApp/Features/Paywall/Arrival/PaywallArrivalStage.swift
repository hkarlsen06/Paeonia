import SwiftUI

extension View {
    /// Plays `player`'s arrival over this view, which must contain the paywall, so the overlay
    /// can read the header's mark slot. Put it outside anything the route re-identifies, so one
    /// overlay lives through the crossfade into the paywall.
    func paywallArrivalStage(_ player: PaywallArrivalPlayer) -> some View {
        overlayPreferenceValue(PaywallHeaderMarkSlot.self) { slot in
            if player.cue != .none {
                PaywallArrivalOverlay(run: player.run, headerSlot: slot, takesTouches: player.takesTouches) {
                    player.skip()
                }
                .transition(.opacity)
            }
        }
    }
}

private struct PaywallArrivalOverlay: View {
    let run: PaywallArrivalRun?
    let headerSlot: Anchor<CGRect>?
    let takesTouches: Bool
    let onTouch: () -> Void

    var body: some View {
        GeometryReader { safeArea in
            GeometryReader { window in
                let geometry = PaywallArrivalGeometry(
                    size: window.size,
                    margins: safeArea.contentMargins(for: .container, edges: .horizontal),
                    headerSlot: headerSlot.map { window[$0] }
                )
                PaywallArrivalBloomView(clock: run?.clock, stage: ArrivalStage(geometry))
                TimelineView(.animation(paused: run?.clock.isRunning != true)) { timeline in
                    let mark = run.flatMap { run in
                        PaywallArrivalTimeline.mark(at: run.clock.time(at: timeline.date), in: geometry)
                    }
                    Canvas { context, _ in
                        if let mark { context.drawPaeoniaMark(mark) }
                    }
                }
            }
            .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onTouch() })
        .allowsHitTesting(takesTouches)
        .accessibilityHidden(true)
    }
}
