import SwiftUI

/// Above the call's buttons while the back camera sends: the flashlight button, then the zoom
/// slider, each only when the camera has it. The row starts at the mute button's left edge and
/// ends at the end button's right edge.
struct CallBackCameraControls: View {
    let backCamera: CallBackCamera
    let engine: any CallEngineActions
    let onZoomEditingChanged: (Bool) -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let isTorchOn = backCamera.isTorchOn {
                CallTorchButton(isOn: isTorchOn) { engine.setBackCameraTorch(!isTorchOn) }
            }
            if let zoom = backCamera.zoom {
                CameraZoomSlider(
                    zoom: zoom, identifier: "calls.zoom", setZoom: engine.setBackCameraZoom,
                    onEditingChanged: onZoomEditingChanged
                )
            }
        }
        .padding(.horizontal, CallControls.circleInset(rowWidth: width))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Turns the back camera's flashlight on or off during a video call. It sits beside the zoom
/// slider, as tall as it.
struct CallTorchButton: View {
    let isOn: Bool
    let toggle: () -> Void

    private static let size: CGFloat = 48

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
