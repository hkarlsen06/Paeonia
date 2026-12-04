import AVKit
import SwiftUI

/// One side's video from the call engine, which keeps the view current while the call runs.
struct CallVideoView: UIViewRepresentable {
    let engine: any CallEngineActions
    let source: CallVideoSource

    func makeUIView(context _: Context) -> UIView {
        Self.configured(engine.makeVideoView(source))
    }

    func updateUIView(_: UIView, context _: Context) {}

    /// Takes the offered size, never the video's own, so a large frame cannot widen the call screen.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    fileprivate static func configured(_ view: UIView) -> UIView {
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }
}

/// One picture of the call screen's stage from the call engine, which keeps the view current while
/// the call runs. It shows the same camera lane or screen for as long as it is on screen, where
/// `CallVideoView` follows the main lane.
struct CallStageVideoView: UIViewRepresentable {
    let engine: any CallEngineActions
    let video: CallStageVideo
    var mirrorsCamera = true

    func makeUIView(context _: Context) -> UIView {
        let view = CallVideoView.configured(engine.makeVideoView(video))
        (view as? CallVideoLayerView)?.allowsMirroring = mirrorsCamera
        return view
    }

    func updateUIView(_ view: UIView, context _: Context) {
        (view as? CallVideoLayerView)?.allowsMirroring = mirrorsCamera
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct CallPartnerFramingReport: ViewModifier {
    let engine: any CallEngineActions
    let callID: UUID
    let surface: CallVideoSurface
    let framing: CallCameraFraming?

    private struct Report: Equatable {
        let callID: UUID
        let framing: CallCameraFraming?
    }

    func body(content: Content) -> some View {
        content
            .task(id: Report(callID: callID, framing: framing)) {
                guard (try? await Task.sleep(for: .milliseconds(180))) != nil else { return }
                engine.setPartnerFraming(framing, from: surface, in: callID)
            }
            .onDisappear { engine.setPartnerFraming(nil, from: surface, in: callID) }
    }
}

/// A clear view behind the partner's photo, which Picture in Picture grows out of while the
/// partner shows no video and this phone's camera is on.
struct CallPictureInPictureAnchorView: UIViewRepresentable {
    let engine: any CallEngineActions
    let partnerPhoto: UUID?
    let partnerName: String

    func makeUIView(context _: Context) -> UIView {
        engine.makePictureInPictureAnchor(partnerPhoto: partnerPhoto, partnerName: partnerName)
    }

    func updateUIView(_: UIView, context _: Context) {}
}

/// The system's picker for AirPods, a headset or a car, which the call screen shows in place of
/// the speaker button while one has the sound. It sits on a filled circle, like a switch that is on,
/// so its symbol takes the circle's inverse color.
struct CallRoutePicker: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor(Color.paeoniaTextInverse)
        picker.activeTintColor = UIColor(Color.paeoniaTextInverse)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}
