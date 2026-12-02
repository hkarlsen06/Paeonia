import CoreMedia
import LiveKitWebRTC
import Testing
import UIKit
@testable import PaeoniaApp

/// The display layer animated its content's place and size on its own at a first frame or a frame of another
/// size, so a picture glided in from its tile's top left corner (a probe of the layer tree, 2026-12-02).
@MainActor
struct CallVideoLayerViewTests {
    @Test func aPictureMovesOnlyWithItsTileAndNeverAnimatesOnItsOwn() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.isHidden = false
        defer { window.isHidden = true }
        let view = CallVideoLayerView(frame: CGRect(x: 0, y: 0, width: 402, height: 330))
        window.addSubview(view)
        view.layoutIfNeeded()

        let changes: [(String, () throws -> Void)] = [
            ("the first frame", { view.enqueue(try Self.frame(1_280, 720), rotation: ._90) }),
            ("a frame of another size", { view.enqueue(try Self.frame(640, 480), rotation: ._90) }),
            ("a turn", { view.enqueue(try Self.frame(640, 480), rotation: ._0) }),
            ("a mirror", { view.isMirrored = true }),
            ("a taller tile", { view.frame = CGRect(x: 0, y: 0, width: 402, height: 874) }),
        ]
        for (change, make) in changes {
            try make()
            view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let animated = Self.layers(under: view.layer).filter { !($0.animationKeys() ?? []).isEmpty }
            #expect(animated.isEmpty, "\(change) animated \(animated.map { "\(type(of: $0))" })")
        }
    }

    private static func layers(under layer: CALayer) -> [CALayer] {
        [layer] + (layer.sublayers ?? []).flatMap { layers(under: $0) }
    }

    private static func frame(_ width: Int, _ height: Int) throws -> CallVideoSample {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw NoPixelBuffer() }
        var sample = CMReadySampleBuffer(
            pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: buffer), presentationTimeStamp: .zero)
        sample.sampleAttachments.displayImmediately = true
        return CallVideoSample(sample)
    }

    private struct NoPixelBuffer: Error {}
}
