import CoreMedia
import LiveKitWebRTC
import Testing
import UIKit
@testable import PaeoniaApp

/// A picture that changed its video gravity glided in from its top left corner, because the display
/// layer animated its content's place on its own (a probe of the layer tree, 2026-12-02).
@MainActor
struct CallVideoLayerViewTests {
    @Test func aPictureMovesOnlyWithItsTileAndNeverAnimatesOnItsOwn() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.isHidden = false
        defer { window.isHidden = true }
        let view = CallVideoLayerView(frame: CGRect(x: 0, y: 0, width: 402, height: 330))
        window.addSubview(view)
        view.enqueue(try Self.frame(), rotation: ._90)
        view.layoutIfNeeded()
        CATransaction.flush()

        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.isMirrored = true
        view.enqueue(try Self.frame(), rotation: ._0)
        view.layoutIfNeeded()
        view.layer.layoutIfNeeded()

        #expect(Self.layers(under: view.layer).count > 2)
        #expect(Self.layers(under: view.layer).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    }

    private static func layers(under layer: CALayer) -> [CALayer] {
        [layer] + (layer.sublayers ?? []).flatMap { layers(under: $0) }
    }

    private static func frame() throws -> CallVideoSample {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, 1_280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        var sample = CMReadySampleBuffer(
            pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: try #require(buffer)), presentationTimeStamp: .zero)
        sample.sampleAttachments.displayImmediately = true
        return CallVideoSample(sample)
    }
}
