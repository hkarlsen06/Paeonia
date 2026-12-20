import SwiftUI

extension View {
    /// The offer stays live. The arrival only draws inside the mark's space.
    func paywallArrivalStage(_ player: PaywallArrivalPlayer) -> some View {
        overlayPreferenceValue(PaywallHeaderMarkSlot.self) { anchor in
            if let anchor, let run = player.run {
                GeometryReader { proxy in
                    let slot = proxy[anchor]
                    if slot.width > 0, slot.height > 0 {
                        PaywallArrivalOverlay(run: run, slot: slot)
                            .position(x: slot.midX, y: slot.midY)
                    }
                }
                .background {
                    PaeoniaWindowTouches { down in
                        if down { player.skip() }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct PaywallArrivalOverlay: View {
    let run: PaywallArrivalRun
    let slot: CGRect

    var body: some View {
        // Keep the artwork's original drawing units, with room for the two halves
        // to meet. Its final frame matches the header mark at either paywall size.
        let scale = slot.width / PaywallArrivalScore.markMaxWidth
        let size = CGSize(
            width: PaywallArrivalScore.markMaxWidth / PaywallArrivalScore.markWidthOfColumn,
            height: (slot.height + PaeoniaSpacing.space16) / scale
        )
        let geometry = PaywallArrivalGeometry(
            size: size, safeArea: EdgeInsets(), margins: EdgeInsets(),
            headerSlot: CGRect(
                x: (size.width - slot.width / scale) / 2, y: (size.height - slot.height / scale) / 2,
                width: slot.width / scale, height: slot.height / scale
            )
        )
        TimelineView(.animation(paused: !run.clock.isRunning)) { timeline in
            let frame = PaywallArrivalTimeline.frame(at: run.clock.time(at: timeline.date), in: geometry)
            Canvas { context, _ in
                context.scaleBy(x: scale, y: scale)
                context.drawPaywallArrival(frame)
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .clipped()
    }
}
