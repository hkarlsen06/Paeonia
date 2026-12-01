import SwiftUI

/// The row of the person's own camera, above the call's buttons: while the back camera sends, the flashlight
/// button, a zoom slider of one compact length centered between them as in the Camera app, and the flip
/// button at the end, in every camera state, so it is never anywhere else. While the back camera sends, the
/// three are one group that stays while the controls hide and falls to the bottom edge (`CallHiddenCorners`),
/// because the flashlight and flip belong with the zoom (the developer, 2026-12-01). Without it, the flip
/// button hides with the call's buttons. A phone on its side runs the row along the edge that is the bottom to
/// the person, with the same order (`CallTurnedHUD`). Upright it starts at the mute button's left edge and ends
/// at the end button's right edge.
struct CallCameraControls: View {
    let center: CallCenter
    let session: CallSession
    /// The flashlight and the flip button show with the call's buttons.
    let showsButtons: Bool
    let onZoomEditingChanged: (Bool) -> Void
    /// The row lines up with the circles of the call's buttons below it. Off, the caller pads it, such as
    /// `CallTurnedHUD` along the edge that is the bottom.
    var alignsToCallButtons = true

    /// Every button in the row, and the slider's capsule, are this tall, which is as tall as the chevron.
    static let buttonSize = PaeoniaSpacing.compactButtonHeight
    /// The zoom slider's length, short of the row's, so it reads as a control and not a bar.
    static let sliderLength: CGFloat = 200

    private var backCamera: CallBackCamera? { center.backCamera }
    private var engine: any CallEngineActions { center.engine }

    @State private var width: CGFloat = 0

    /// The flashlight and flip stay with the zoom slider while the controls hide.
    private var showsGroup: Bool { showsButtons || backCamera?.zoom != nil }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let isTorchOn = backCamera?.isTorchOn {
                CallTorchButton(isOn: isTorchOn) { engine.setBackCameraTorch(!isTorchOn) }
                    .opacity(showsGroup ? 1 : 0)
                    .allowsHitTesting(showsGroup)
                    .accessibilityHidden(!showsGroup)
            } else if backCamera?.zoom != nil {
                // Keeps the slider centered between the row's ends.
                Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
            }
            Spacer(minLength: 0)
            if let zoom = backCamera?.zoom {
                CameraZoomSlider(
                    zoom: zoom, identifier: "calls.zoom", setZoom: engine.setBackCameraZoom,
                    onEditingChanged: onZoomEditingChanged, height: Self.buttonSize
                )
                .frame(maxWidth: Self.sliderLength)
                .layoutPriority(1)
                .transition(.opacity)
                // A touch on the slider only zooms. Without this the call screen's tap toggled the controls, and
                // on a turned phone a drag along the slider was the swipe down that shrinks the call.
                .gesture(DragGesture(minimumDistance: 0))
                Spacer(minLength: 0)
            }
            // Gone, not faded, so the slider keeps the room between the same margins.
            if showsGroup {
                CallRowFlipButton(hint: session.flipHint) { engine.flipCamera() }
                    .transition(.opacity)
            } else {
                Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
            }
        }
        .padding(.horizontal, alignsToCallButtons ? CallControls.circleInset(rowWidth: width) : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The slider comes with the back camera's first frame, which can be while the controls hide.
        .animation(PaeoniaMotion.callOverlay, value: backCamera?.zoom != nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Switches between the front and the back camera from the row above the call's buttons, as tall
/// as the flashlight button.
private struct CallRowFlipButton: View {
    let hint: LocalizedStringResource
    let flip: () -> Void

    private static let size = CallCameraControls.buttonSize

    var body: some View {
        Button(action: flip) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .callTurned()
                .frame(width: Self.size, height: Self.size)
                .background { Circle().fill(.clear).glassEffect(.regular.interactive(), in: Circle()) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.callsFlipCamera))
        .accessibilityHint(Text(hint))
        .accessibilityIdentifier("calls.flip")
    }
}

/// Turns the back camera's flashlight on or off during a video call. It sits beside the zoom
/// slider, as tall as it.
struct CallTorchButton: View {
    let isOn: Bool
    let toggle: () -> Void

    private static let size = CallCameraControls.buttonSize

    var body: some View {
        Button {
            PaeoniaHaptics.flashlightSwitched(on: !isOn)
            toggle()
        } label: {
            Image(systemName: isOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(isOn ? Color.black : Color.white)
                .contentTransition(.symbolEffect(.replace))
                .callTurned()
                .frame(width: Self.size, height: Self.size)
                .background {
                    if isOn {
                        Circle().fill(.white)
                    } else {
                        Circle().fill(.clear).glassEffect(.regular.interactive(), in: Circle())
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.callsFlashlight))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityIdentifier("calls.flashlight")
    }
}
