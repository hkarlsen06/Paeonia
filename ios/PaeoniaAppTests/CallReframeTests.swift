import CoreGraphics
import Testing
@testable import PaeoniaApp

/// The first frame of a lane's other cut, or of its uncut picture, keeps the face where the frame before drew it.
struct CallReframeTests {
    private typealias Picture = CallReframe.Picture
    private static let screen = CGSize(width: 402, height: 874)
    private static let strip = CGSize(width: 402, height: 330)

    /// This person flipped back to one camera, so Robin's lone camera filled the whole screen with frames still
    /// cut to the 1.22 strip, and then sends them uncut.
    @Test func uncutFramesFirstDrawAsLargeAsTheCutOnesFilledTheScreen() {
        let reframe = CallReframe(
            Picture(shape: 1.22, showsWhole: false, isCut: true),
            Picture(shape: 9 / 16, showsWhole: false, isCut: false), camera: 9 / 16)

        #expect(abs(reframe.scale(in: Self.screen) - 1.22 / (9 / 16)) < 0.001)
    }

    /// An uncut picture filling the strip shows the same part of the camera as the strip's cut shown whole.
    @Test func aCutToTheTilesOwnShapeLeavesThePictureWhereItWas() {
        let reframe = CallReframe(
            Picture(shape: 9 / 16, showsWhole: false, isCut: false),
            Picture(shape: 402.0 / 330, showsWhole: true, isCut: true), camera: 9 / 16)

        #expect(abs(reframe.scale(in: Self.strip) - 1) < 0.001)
    }

    /// Robin's face comes cut to 4:3 until their phone hears this screen's strip, then cut to it, both across
    /// the camera's whole width, so the face filling the strip first draws as large as the 4:3 cut did.
    @Test func aNewCutFillingTheSameTileFirstDrawsAsTheOldCutDid() {
        let reframe = CallReframe(
            Picture(shape: 4.0 / 3, showsWhole: false, isCut: true),
            Picture(shape: 1.22, showsWhole: false, isCut: true), camera: 9 / 16)

        #expect(abs(reframe.scale(in: Self.strip) - (4.0 / 3) / 1.22) < 0.001)
    }

    /// Robin holds their phone on its side and swaps, so their main camera's 4:3, a window across the 16:9
    /// camera's height, becomes the iPad's 2.29 strip, a window across its width. Neither cut is the camera's
    /// whole picture: the 4:3 frame drew the camera 447 × 16 / 9 points wide, and the strip draws it 447 × 2.29.
    @Test func aSwapBetweenTwoCutsMeasuresBothAgainstTheWholeCamera() {
        let tile = CGSize(width: 1_024, height: 447)
        let reframe = CallReframe(
            Picture(shape: 4.0 / 3, showsWhole: true, isCut: true),
            Picture(shape: 2.29, showsWhole: true, isCut: true), camera: 16.0 / 9)

        #expect(abs(reframe.scale(in: tile) - (16.0 / 9) / 2.29) < 0.001)
    }
}
