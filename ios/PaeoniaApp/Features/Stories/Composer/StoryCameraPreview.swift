import AVFoundation
import SwiftUI
import UIKit

/// The live camera image, filling its frame. It shows the composer's one `PreviewView`.
struct StoryCameraPreview: UIViewRepresentable {
    let view: PreviewView

    func makeUIView(context _: Context) -> PreviewView { view }

    func updateUIView(_: PreviewView, context _: Context) {}

    /// Make one per camera, before the camera starts, and keep it. Giving a preview the
    /// session waits until a start under way has finished, which blocked the app for
    /// seconds when a new preview appeared as the camera came back on.
    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        /// Told when the layer starts or stops showing the camera's frames. A stopped or frozen
        /// layer keeps its last frame.
        var onPreviewingChange: (Bool) -> Void = { _ in }
        private var previewingObservation: NSKeyValueObservation?

        var previewLayer: AVCaptureVideoPreviewLayer {
            // swiftlint:disable:next force_cast
            layer as! AVCaptureVideoPreviewLayer
        }

        init(camera: StoryCamera) {
            super.init(frame: .zero)
            previewLayer.session = camera.session
            previewLayer.videoGravity = .resizeAspectFill
            camera.attach(previewLayer)
            // The observation is the view's, so it must not keep the view.
            previewingObservation = previewLayer.observe(\.isPreviewing) { [weak self] layer, _ in
                let isPreviewing = layer.isPreviewing
                Task { @MainActor in self?.onPreviewingChange(isPreviewing) }
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }
    }
}
