import SwiftUI

/// The row of the person's own camera, above the call's buttons: while the back camera sends, the flashlight
/// button and the zoom slider filling the space between, and the flip button at the end, in every
/// camera state, so it is never anywhere else. The flashlight and the flip button hide with the call's
/// buttons, and the slider stays and falls to the bottom edge (`CallHiddenCorners`). A phone on its side runs
/// the row along the edge that is the bottom to the person, with the same order (`CallTurnedHUD`). Upright it
/// starts at the mute button's left edge and ends at the end button's right edge.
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

    private var backCamera: CallBackCamera? { center.backCamera }
    private var engine: any CallEngineActions { center.engine }

    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let isTorchOn = backCamera?.isTorchOn {
                CallTorchButton(isOn: isTorchOn) { engine.setBackCameraTorch(!isTorchOn) }
                    .opacity(showsButtons ? 1 : 0)
                    .allowsHitTesting(showsButtons)
                    .accessibilityHidden(!showsButtons)
            }
            if let zoom = backCamera?.zoom {
                CameraZoomSlider(
                    zoom: zoom, identifier: "calls.zoom", setZoom: engine.setBackCameraZoom,
                    onEditingChanged: onZoomEditingChanged, height: Self.buttonSize
                )
                .frame(maxWidth: .infinity)
                .transition(.opacity)
                // A touch on the slider only zooms. Without this the call screen's tap toggled the controls, and
                // on a turned phone a drag along the slider was the swipe down that shrinks the call.
                .gesture(DragGesture(minimumDistance: 0))
            } else {
                Spacer(minLength: 0)
            }
            // Gone, not faded, so the slider keeps the room between the same margins.
            if showsButtons {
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
