import SwiftUI

/// Zooms a camera, in a video call or the story camera, counted as the Camera app counts it. The
/// slider moves on a log scale, so 0.5× to 1× takes as much room as 1× to 2×. The phone taps as
/// the slider passes one of the camera's stops, such as 1× and 2×, and tapping the number zooms
/// back to 1×.
struct CameraZoomSlider: View {
    let zoom: CameraZoom
    let identifier: String
    let setZoom: (Double) -> Void
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// The capsule's height, such as a row of buttons of one height. Nil is as tall as the slider
    /// needs.
    var height: CGFloat?

    @Environment(\.callTurn) private var turn
    @Environment(\.layoutDirection) private var layoutDirection

    /// With the charging port on the left (`.right`), portrait-right is the slider's bottom, so right-to-left keeps
    /// 1× and the least zoom at the bottom and slides up to zoom in.
    private var direction: LayoutDirection { turn == .right ? .rightToLeft : layoutDirection }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Button { changeZoom(to: 1) } label: {
                // As wide as the widest value, so the slider never moves while the number changes.
                Text(verbatim: CameraZoom.label(8.8))
                    .hidden()
                    .overlay {
                        Text(verbatim: CameraZoom.label(zoom.factor)).fixedSize().callTurned()
                            // Right-to-left mirrors a rotation too, which turned the number upside down for `.right`.
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    .font(PaeoniaTypography.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            Slider(
                value: Binding(get: { log(zoom.factor) }, set: { changeZoom(to: exp($0)) }),
                in: log(zoom.range.lowerBound)...log(zoom.range.upperBound),
                onEditingChanged: onEditingChanged
            )
            .tint(.white)
            .accessibilityLabel(Text(.cameraZoom))
            .accessibilityValue(Text(verbatim: CameraZoom.label(zoom.factor)))
            .accessibilityAction(named: Text(.cameraZoomReset)) { changeZoom(to: 1) }
            .accessibilityIdentifier(identifier)
            // Mirrored whole, because a right-to-left `Slider` put its knob at the right end and drew its fill
            // from the left one, so the two never met.
            .environment(\.layoutDirection, .leftToRight)
            .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, height == nil ? PaeoniaSpacing.space8 : 0)
        .environment(\.layoutDirection, direction)
        .frame(height: height)
        .paeoniaGlassEffect(.regular, in: Capsule())
        // Flipping to a camera that can't zoom mid-drag removes the slider before the drag can end.
        .onDisappear { onEditingChanged(false) }
    }

    /// A stop counts when the zoom passes it or lands on it, not when it leaves one it sat on.
    private func changeZoom(to factor: Double) {
        let old = zoom.factor
        if zoom.stops.contains(where: { (old < $0 && $0 <= factor) || (factor <= $0 && $0 < old) }) {
            PaeoniaHaptics.selection()
        }
        setZoom(factor)
    }
}
