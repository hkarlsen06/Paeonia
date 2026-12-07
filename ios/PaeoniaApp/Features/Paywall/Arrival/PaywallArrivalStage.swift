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

    @State private var isReadyToWarmUp = false

    private static let warmUpDelay = Duration.milliseconds(500)

    var body: some View {
        GeometryReader { safeArea in
            GeometryReader { window in
                let geometry = PaywallArrivalGeometry(
                    size: window.size,
                    safeArea: safeArea.safeAreaInsets,
                    margins: safeArea.contentMargins(for: .container, edges: .horizontal),
                    headerSlot: headerSlot.map { window[$0] }
                )
                TimelineView(.animation(paused: run?.clock.isRunning != true)) { timeline in
                    let frame = run.map { run in
                        PaywallArrivalTimeline.frame(at: run.clock.time(at: timeline.date), in: geometry)
                    }
                    Canvas { context, _ in
                        if let frame {
                            context.drawPaywallArrival(frame)
                        } else if isReadyToWarmUp {
                            context.warmUpPaywallArrival(in: geometry)
                        }
                    }
                }
            }
            .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onTouch() })
        .allowsHitTesting(takesTouches)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(for: Self.warmUpDelay)
            isReadyToWarmUp = true
        }
    }
}

private extension GraphicsContext {
    /// Draws a still of every beat, too faint to see. A canvas sets up each kind of drawing
    /// (additive light, a blurred layer, a clip) the first time it meets it, which stalled the
    /// piece's first frames by 0.28 s when measured, so it meets them all before the piece.
    func warmUpPaywallArrival(in geometry: PaywallArrivalGeometry) {
        var faint = self
        faint.opacity = 0.004
        for beat in PaywallArrivalBeat.allCases {
            faint.drawPaywallArrival(PaywallArrivalTimeline.frame(at: beat.stillTime, in: geometry))
        }
    }
}
