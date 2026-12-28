import CoreGraphics
import Testing
@testable import PaeoniaApp

struct StatusBarContrastTests {
    private func wantsDark(after brightnesses: [Double]) -> Bool {
        var contrast = StatusBarContrast()
        brightnesses.forEach { contrast.measured($0) }
        return contrast.wantsDarkText
    }

    @Test func theFirstPictureDecidesAtOnce() {
        #expect(!wantsDark(after: []))
        #expect(wantsDark(after: [0.9]))
        #expect(!wantsDark(after: [0.1]))
    }

    @Test func aChangeNeedsTwoMeasurementsInARow() {
        #expect(!wantsDark(after: [0.1, 0.9]))
        #expect(wantsDark(after: [0.1, 0.9, 0.9]))
        #expect(!wantsDark(after: [0.1, 0.9, 0.1, 0.9]))
        #expect(!wantsDark(after: [0.9, 0.1, 0.1]))
    }

    @Test func lightInBetweenKeepsTheTextAsItIs() {
        #expect(wantsDark(after: [0.9, 0.5, 0.55, 0.5, 0.55]))
        #expect(!wantsDark(after: [0.1, 0.5, 0.55, 0.5, 0.55]))
    }

    /// White above and black below, with the picture as large as the screen.
    @Test func onlyTheTopOfThePictureCounts() throws {
        let context = try #require(CGContext(
            data: nil, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 100, width: 100, height: 100))
        let picture = try #require(context.makeImage())
        let screen = CGRect(x: 0, y: 0, width: 100, height: 200)

        func brightness(of strip: CGRect, visible: CGRect) throws -> Double {
            try #require(PictureBrightness.of(picture, at: screen, visible: visible, strip: strip))
        }
        #expect(try brightness(of: CGRect(x: 0, y: 0, width: 100, height: 20), visible: screen) > 0.95)
        #expect(try brightness(of: CGRect(x: 0, y: 180, width: 100, height: 20), visible: screen) < 0.05)
        // A cropped picture leaves black behind the status bar.
        let below = CGRect(x: 0, y: 50, width: 100, height: 100)
        #expect(try brightness(of: CGRect(x: 0, y: 0, width: 100, height: 20), visible: below) < 0.05)
    }

    /// The camera's frame lies on its side, so the screen's top is the frame's left edge.
    @Test func aCameraFrameIsReadOnlyInTheRegion() throws {
        let width = 40, height = 20, bytesPerRow = 64
        var plane = [UInt8](repeating: 0, count: bytesPerRow * height)
        for row in 0..<height { for column in 0..<4 { plane[row * bytesPerRow + column] = 255 } }
        func brightness(_ region: CGRect) -> Double? {
            plane.withUnsafeBytes { bytes in
                bytes.baseAddress.flatMap {
                    PictureBrightness.of(
                        plane: $0, width: width, height: height, bytesPerRow: bytesPerRow, region: region
                    )
                }
            }
        }
        #expect(try #require(brightness(CGRect(x: 0, y: 0, width: 0.1, height: 1))) == 1)
        #expect(try #require(brightness(CGRect(x: 0.5, y: 0, width: 0.5, height: 1))) == 0)
    }
}

/// The still that stands in for a photo has to lie the way the viewfinder shows it, or the editor lays
/// the photo out in the wrong shape.
struct StoryCameraFrameTests {
    @Test(arguments: [
        // An upright iPhone: the back camera, an iPhone 18's front camera, and an older one's.
        (viewfinder: 90.0, frame: 0.0, left: 90),
        (viewfinder: 0.0, frame: 270.0, left: 90),
        (viewfinder: 90.0, frame: 90.0, left: 0),
        // An iPad on either side.
        (viewfinder: 0.0, frame: 0.0, left: 0),
        (viewfinder: 180.0, frame: 0.0, left: 180),
        (viewfinder: 270.0, frame: 270.0, left: 0),
    ])
    func aFrameTurnsOnlyWhatIOSHasNotTurned(viewfinder: Double, frame: Double, left: Int) {
        #expect(StoryCamera.Frame.angle(ofViewfinder: viewfinder, ofFrame: frame) == left)
    }
}
