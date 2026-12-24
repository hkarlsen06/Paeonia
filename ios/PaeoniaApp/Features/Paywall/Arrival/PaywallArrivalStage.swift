import SwiftUI

extension View {
    /// Plays `player`'s arrival over this view, which must contain the paywall, so the overlay
    /// can read the header's mark slot. Put it outside anything the route re-identifies, so one
    /// overlay lives through the crossfade into the paywall.
    func paywallArrivalStage(_ player: PaywallArrivalPlayer) -> some View {
        overlayPreferenceValue(PaywallHeaderSlot.self) { slot in
            if player.cue != .none {
                PaywallArrivalOverlay(run: player.run, slot: slot, takesTouches: player.takesTouches) {
                    player.skip()
                }
                .transition(.opacity)
            }
        }
    }
}

private struct PaywallArrivalOverlay: View {
    let run: PaywallArrivalRun?
    let slot: PaywallHeaderSlot.Value
    let takesTouches: Bool
    let onTouch: () -> Void

    var body: some View {
        GeometryReader { safeArea in
            GeometryReader { window in
                let geometry = PaywallArrivalGeometry(
                    size: window.size,
                    margins: safeArea.contentMargins(for: .container, edges: .horizontal),
                    landing: slot.map { slot in
                        switch slot {
                        case let .mark(anchor): .mark(window[anchor])
                        case let .canvas(anchor): .canvas(window[anchor])
                        }
                    }
                )
                PaywallArrivalBloomView(clock: run?.clock, stage: ArrivalStage(geometry))
                TimelineView(.animation(paused: run?.clock.isRunning != true)) { timeline in
                    let time = run?.clock.time(at: timeline.date)
                    let mark = time.flatMap { PaywallArrivalTimeline.mark(at: $0, in: geometry) }
                    let unfolding = time.flatMap { PaywallArrivalUnfolding(at: $0, in: geometry) }
                    Canvas { context, _ in
                        if let mark { context.drawPaeoniaMark(mark) }
                        if let unfolding { context.drawPaywallArrivalUnfolding(unfolding) }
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
