import CoreGraphics
import Testing
@testable import PaeoniaApp

/// The first frame of a lane's other kind, cut or uncut, keeps the face where the frame before drew it.
struct CallReframeTests {
    private typealias Picture = CallReframe.Picture
    private static let screen = CGSize(width: 402, height: 874)

    /// This person flipped back to one camera, so Robin's lone camera filled the whole screen with frames still
    /// cut to the 1.22 strip, and then sends them uncut.
    @Test func uncutFramesFirstDrawAsLargeAsTheCutOnesFilledTheScreen() {
        let reframe = CallReframe(
            Picture(shape: 1.22, showsWhole: false), Picture(shape: 9 / 16, showsWhole: false), uncut: 9 / 16)

        #expect(abs(reframe.scale(in: Self.screen) - 1.22 / (9 / 16)) < 0.001)
    }

    /// An uncut picture filling the strip shows the same part of the camera as the strip's cut shown whole.
    @Test func aCutToTheTilesOwnShapeLeavesThePictureWhereItWas() {
        let strip = CGSize(width: 402, height: 330)
        let reframe = CallReframe(
            Picture(shape: 9 / 16, showsWhole: false), Picture(shape: 402.0 / 330, showsWhole: true), uncut: 9 / 16)

        #expect(abs(reframe.scale(in: strip) - 1) < 0.001)
    }

    /// Robin's face comes cut to 4:3 until their phone hears this screen's strip, then cut to it, both across
    /// the camera's whole width, so the face filling the strip first draws as large as the 4:3 cut did.
    @Test func aNewCutFillingTheSameTileFirstDrawsAsTheOldCutDid() {
        let strip = CGSize(width: 402, height: 330)
        let reframe = CallReframe(
            Picture(shape: 4.0 / 3, showsWhole: false), Picture(shape: 1.22, showsWhole: false), uncut: 9 / 16)

        #expect(abs(reframe.scale(in: strip) - (4.0 / 3) / 1.22) < 0.001)
    }
}
