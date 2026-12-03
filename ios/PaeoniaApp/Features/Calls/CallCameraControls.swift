import SwiftUI

/// The row of the person's own camera, above the call's buttons: while the back camera sends, the flashlight button on
/// the mute button's center line, a zoom slider filling the room between, `PaeoniaSpacing.space8` from each as other
/// button pairs are, and the flip button on the end button's, in every camera state, so it is never anywhere else.
/// While the back camera sends and is big, the three are one group that stays while the controls hide and falls
/// straight down to the screen's bottom edge, on a phone turned too, so it is always by the charging port and never
/// leaves the call's buttons' lines (`CallOverlayChrome`), because the flashlight and flip belong with the zoom (the
/// developer, 2026-12-01). Otherwise the row hides with the call's buttons. A turned phone sees the row as a column
/// beside the call's buttons' column, its symbols turned to the person.
struct CallCameraControls: View {
    let center: CallCenter
    let session: CallSession
    /// The flashlight and the flip button show with the call's buttons.
    let showsButtons: Bool
    /// The group stays while the call's buttons hide (`CallOverlayChrome.Input.keepsCameraGroup`).
    let keepsGroup: Bool
    let onZoomEditingChanged: (Bool) -> Void
    /// A tap on the flashlight or flip button, which starts the controls' wait to hide over.
    var touched: () -> Void = {}

    /// Every button in the row, and the slider's capsule, are this tall, which is as tall as the chevron.
    nonisolated static let buttonSize = PaeoniaSpacing.compactButtonHeight

    /// The gap between two controls of the row, as between other button pairs.
    nonisolated static let gap = PaeoniaSpacing.space8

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
        HStack(spacing: Self.gap) {
            // Gone, not faded, so the controls that stay keep their places.
            if let isTorchOn = backCamera?.isTorchOn, showsGroup {
                CallTorchButton(isOn: isTorchOn) {
                    engine.setBackCameraTorch(!isTorchOn)
                    touched()
                }
                    .transition(.opacity)
            } else if backCamera?.isTorchOn != nil || backCamera?.zoom != nil {
                // Keeps the slider's start where the flashlight button's end is.
                Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
            }
            if let zoom = backCamera?.zoom, showsGroup {
                CameraZoomSlider(
                    zoom: zoom, identifier: "calls.zoom", setZoom: engine.setBackCameraZoom,
                    onEditingChanged: onZoomEditingChanged, height: Self.buttonSize
                )
                .frame(maxWidth: .infinity)
                .transition(.opacity)
                // A touch on the slider only zooms. Without this the call screen's tap toggled the controls, and
                // on a turned phone a drag along the slider was the swipe down that shrinks the call.
                .gesture(DragGesture(minimumDistance: 0))
            } else if backCamera?.zoom != nil {
                Color.clear.frame(maxWidth: .infinity, maxHeight: Self.buttonSize)
            } else {
                Spacer(minLength: 0)
            }
            // Gone, not faded, so the slider keeps the room between the same margins.
            if showsGroup {
                CallRowFlipButton(hint: session.flipHint) {
                    engine.flipCamera()
                    touched()
                }
                    .transition(.opacity)
            } else {
                Color.clear.frame(width: Self.buttonSize, height: Self.buttonSize)
            }
        }
        .padding(.horizontal, Self.inset(rowWidth: width))
        .frame(maxWidth: .infinity, alignment: .leading)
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
    /// flashlight button at the start, the flip button at the end, and the zoom slider between them, `gap` from each.
    static func spots(width: CGFloat, inset: CGFloat, torch: Bool, zoom: Bool) -> [CallCameraControl: CGRect] {
        let size = buttonSize
        var spots: [CallCameraControl: CGRect] = [
            .flip: CGRect(x: width - inset - size, y: 0, width: size, height: size),
        ]
        if torch {
            spots[.flashlight] = CGRect(x: inset, y: 0, width: size, height: size)
        }
        if zoom {
            let start = inset + size + gap
            spots[.zoom] = CGRect(x: start, y: 0, width: max(0, width - inset - size - gap - start), height: size)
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
        // The symbol grows with the text size only as far as its circle, which stays the call buttons' size.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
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

    /// What the latest tap asked for, so the switch's tap plays once the flashlight did it, and never for one
    /// that didn't turn on.
    @State private var asked: Bool?

    var body: some View {
        Button {
            asked = !isOn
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
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel(Text(.callsFlashlight))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityIdentifier("calls.flashlight")
        .onChange(of: isOn) { _, isOn in
            guard asked == isOn else { return }
            asked = nil
            PaeoniaHaptics.flashlightSwitched(on: isOn)
        }
    }
}
