import SwiftUI

/// Above the call's buttons: while the back camera sends, the flashlight button, then the zoom
/// slider, each only when the camera has it, and while the person's own camera is the big video,
/// the button for both cameras and the flip button at the end, because they have no preview to sit
/// on. While both cameras share the screen with the partner, the flip button and the zoom slider sit
/// in their picture instead (`CallTileControls`). The row starts at the mute button's left edge and
/// ends at the end button's right edge.
struct CallCameraControls: View {
    let center: CallCenter
    let session: CallSession
    let stage: CallStage
    let onZoomEditingChanged: (Bool) -> Void

    /// Every button in the row, and the slider's capsule, are this tall, which is as tall as the chevron
    /// and the flip button and slider in the picture above, so they share one center line and one size.
    static let buttonSize = PaeoniaSpacing.compactButtonHeight

    private var backCamera: CallBackCamera? { center.backCamera }
    private var engine: any CallEngineActions { center.engine }
    private var showsFlip: Bool { stage.fills(.local) }
    private var hasControlsInTile: Bool { showsFlip && session.arrangement(of: .local).isInset }

    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let isTorchOn = backCamera?.isTorchOn {
                CallTorchButton(isOn: isTorchOn) { engine.setBackCameraTorch(!isTorchOn) }
            }
            if let zoom = backCamera?.zoom, !hasControlsInTile {
                CameraZoomSlider(
                    zoom: zoom, identifier: "calls.zoom", setZoom: engine.setBackCameraZoom,
                    onEditingChanged: onZoomEditingChanged, height: Self.buttonSize
                )
            }
            if showsFlip {
                Spacer(minLength: 0)
                if session.offersBothCameras {
                    CallBothCamerasButton(session: session) {
                        engine.setBothCameras(!session.camera.mode.isBoth)
                    }
                }
                if !hasControlsInTile {
                    CallRowFlipButton { engine.flipCamera() }
                }
            }
        }
        .padding(.horizontal, CallControls.circleInset(rowWidth: width))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Switches between the front and the back camera from the row above the call's buttons, as tall
/// as the flashlight button.
private struct CallRowFlipButton: View {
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

/// Turns the second camera on or off, so both cameras send. It sits beside the flip button above the
/// call's buttons, as tall as the flashlight button, while the person's own camera is the big video.
/// It stays lit while the person wants both, though something stops them for now, such as a share,
/// and then it is dimmed, and VoiceOver says why.
struct CallBothCamerasButton: View {
    let session: CallSession
    let toggle: () -> Void

    private static let size = CallCameraControls.buttonSize

    private var isOn: Bool { session.camera.mode.isBoth }
    private var block: CallBothCamerasBlock? { session.localCameras.plan.bothBlock }

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "rectangle.inset.topleading.filled")
                .font(.body.weight(.semibold))
                .foregroundStyle(isOn ? Color.black : Color.white)
                .callTurned()
                .accessibilityHidden(true)
                .frame(width: Self.size, height: Self.size)
                .background {
                    if isOn {
                        Circle().fill(.white)
                    } else {
                        Circle().fill(.clear).glassEffect(.regular.interactive(), in: Circle())
                    }
                }
                .opacity(block == nil ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(block != nil)
        .accessibilityLabel(Text(.callsBothCameras))
        .accessibilityHint(block.map(Self.reason) ?? Text(verbatim: ""))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityIdentifier("calls.bothCameras")
    }

    private static func reason(_ block: CallBothCamerasBlock) -> Text {
        switch block {
        case .unsupported: Text(verbatim: "")
        case .sharingScreen: Text(.callsBothCamerasSharingScreen)
        case .sleepMode: Text(.callsBothCamerasSleepMode)
        case .heat: Text(.callsBothCamerasHeat)
        }
    }
}
