import AVFoundation
import Testing
@testable import PaeoniaApp

/// The square front camera's crop for the shape the partner's tile shows it in, as the device probe measured
/// its frames turn (2026-12-03): 16:9 is tall upright and wide on its side.
struct CallFrameShapeTests {
    private static let ratios = ["1x1", "16x9", "9x16", "4x3", "3x4"]
        .map { AVCaptureDevice.AspectRatio(rawValue: "AVCaptureAspectRatio\($0)") }

    private static func nearest(_ aspectRatio: CGFloat, sideways: Bool) -> String {
        CallFrameShape.name(CallFrameShape.ratio(nearest: aspectRatio, sideways: sideways, in: ratios))
    }

    @Test func aTallScreenGetsTheTallestPictureAndAWideOneTheWidest() {
        let tallScreen: CGFloat = 402 / 874
        let wideScreen: CGFloat = 874 / 402
        #expect(Self.nearest(tallScreen, sideways: false) == "16x9")
        #expect(Self.nearest(wideScreen, sideways: false) == "9x16")
        #expect(Self.nearest(tallScreen, sideways: true) == "9x16")
        #expect(Self.nearest(wideScreen, sideways: true) == "16x9")
    }

    @Test func theMainPictureOfBothCamerasNeedsNoCut() {
        #expect(Self.nearest(3 / 4, sideways: false) == "4x3")
        #expect(Self.nearest(4 / 3, sideways: true) == "4x3")
    }

    /// FaceTime's strip beside an upright 3:4 picture, and a strip near square.
    @Test func aStripGetsTheShapeACenteredCropKeepsTheMostOf() {
        #expect(Self.nearest(1.22, sideways: false) == "3x4")
        #expect(Self.nearest(1.4, sideways: false) == "3x4")
        #expect(Self.nearest(0.82, sideways: true) == "3x4")
        #expect(Self.nearest(1.02, sideways: true) == "1x1")
    }

    @Test func aCameraWithOneShapeHasNoChoice() {
        #expect(CallFrameShape.ratio(nearest: 0.5, sideways: false, in: []) == nil)
        #expect(CallFrameShape.sensorAspectRatio(Self.ratios[1]) == 16.0 / 9)
    }
}
