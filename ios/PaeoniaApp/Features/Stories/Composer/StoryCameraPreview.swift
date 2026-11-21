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

        var previewLayer: AVCaptureVideoPreviewLayer {
            // swiftlint:disable:next force_cast
            layer as! AVCaptureVideoPreviewLayer
        }

        init(camera: StoryCamera) {
            super.init(frame: .zero)
            previewLayer.session = camera.session
            previewLayer.videoGravity = .resizeAspectFill
            camera.attach(previewLayer)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }
    }
}
