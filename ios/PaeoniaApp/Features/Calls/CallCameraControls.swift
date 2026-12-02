import SwiftUI

/// The row of the person's own camera, above the call's buttons: while the back camera sends, the flashlight
/// button, a zoom slider of one compact length centered between them as in the Camera app, and the flip
/// button at the end, in every camera state, so it is never anywhere else. While the back camera sends and is
/// big, the three are one group that stays while the controls hide and falls to the bottom edge
/// (`CallOverlayChrome`), because the flashlight and flip belong with the zoom (the developer, 2026-12-01).
/// Otherwise the row hides with the call's buttons. A phone on its side runs the row along the edge that is the
/// bottom to the person, as long and in the same order as upright. While the controls show, upright
/// or turned, the row is a row of the screen above the call's buttons, with the flashlight button on the mute
/// button's center line and the flip button on the end button's, so a turned phone sees it as a column beside
/// the call's buttons' column.
struct CallCameraControls: View {
    let center: CallCenter
    let session: CallSession
    /// The flashlight and the flip button show with the call's buttons.
    let showsButtons: Bool
    /// The group stays while the call's buttons hide (`CallOverlayChrome.Input.keepsCameraGroup`).
    let keepsGroup: Bool
    let onZoomEditingChanged: (Bool) -> Void
    /// The row lines up with the center lines of the call's buttons below it. Off, the caller pads it, such as
    /// the call screen along the edge that is the bottom while the controls hide on a turned phone.
    var alignsToCallButtons = true

    /// Every button in the row, and the slider's capsule, are this tall, which is as tall as the chevron.
    nonisolated static let buttonSize = PaeoniaSpacing.compactButtonHeight
    /// The zoom slider's length, short of the row's, so it reads as a control and not a bar.
    nonisolated static let sliderLength: CGFloat = 200

    /// How far the row's outer buttons sit in from the edges of a row `width` wide, which holds five of the call's
    /// buttons: their edges are as far in as the call's outer circles' centers are, so the flashlight button is
    /// centered on mute and the flip button on end.
    nonisolated static func inset(rowWidth width: CGFloat) -> CGFloat {
        CallControls.circleInset(rowWidth: width) + (CallControlButton.size - buttonSize) / 2
    }

    private var backCamera: CallBackCamera? { center.backCamera }
    private var engine: any CallEngineActions { center.engine }

    @State private var width: CGFloat = 0

    private var showsGroup: Bool { showsButtons || keepsGroup }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            // Gone, not faded, like the flip button below.
            if let isTorchOn = backCamera?.isTorchOn, showsGroup {
                CallTorchButton(isOn: isTorchOn) { engine.setBackCameraTorch(!isTorchOn) }
                    .transition(.opacity)
            } else if backCamera?.isTorchOn != nil || backCamera?.zoom != nil {
                // Keeps the slider centered between the row's ends.
                Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
            }
            Spacer(minLength: 0)
            if let zoom = backCamera?.zoom, showsGroup {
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
            } else if backCamera?.zoom != nil {
                Color.clear.frame(maxWidth: Self.sliderLength, maxHeight: Self.buttonSize).layoutPriority(1)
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
        .padding(.horizontal, alignsToCallButtons ? Self.inset(rowWidth: width) : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        // What stays over the video while the call's buttons hide drops its glass (`PaeoniaGlassMode`).
        .environment(\.paeoniaGlassMode, showsButtons ? .glass : .plain)
        // The slider comes with the back camera's first frame, which can be while the controls hide.
        .animation(PaeoniaMotion.callOverlay, value: backCamera?.zoom != nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A control of the person's camera row (`CallCameraControls`).
nonisolated enum CallCameraControl: String, Hashable, Sendable, CaseIterable {
    case flashlight, zoom, flip
}

nonisolated extension CallCameraControls {
    /// Where the row's controls sit in a row `width` wide whose ends are `inset` in, as `body` lays them out: the
    /// flashlight button at the start, the flip button at the end, and the zoom slider centered between them.
    static func spots(width: CGFloat, inset: CGFloat, torch: Bool, zoom: Bool) -> [CallCameraControl: CGRect] {
        let size = buttonSize
        var spots: [CallCameraControl: CGRect] = [
            .flip: CGRect(x: width - inset - size, y: 0, width: size, height: size),
        ]
        if torch {
            spots[.flashlight] = CGRect(x: inset, y: 0, width: size, height: size)
        }
        if zoom {
            // The flashlight's place, two spacers and the flip button, with the stack's spacing between all five.
            let length = min(sliderLength, max(0, width - 2 * inset - 2 * size - 4 * PaeoniaSpacing.space12))
            spots[.zoom] = CGRect(x: (width - length) / 2, y: 0, width: length, height: size)
        }
        return spots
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
                .background { Circle().fill(.clear).paeoniaGlassEffect(.regular.interactive(), in: Circle()) }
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
                        Circle().fill(.clear).paeoniaGlassEffect(.regular.interactive(), in: Circle())
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.callsFlashlight))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityIdentifier("calls.flashlight")
    }
}
