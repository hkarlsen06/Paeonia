import SwiftUI

/// The form is a page in their album. It lifts by the corner beside Save and turns over to the left, and the memory
/// lies on the page behind it. It needs no photo, and moves none.
struct MemoryPageTurn: View {
    let run: MemoryMomentRun
    let time: TimeInterval
    let window: CGSize

    private var turn: CGFloat {
        MemoryMomentScore.share(
            time, of: MemoryMomentScore.Page.turn,
            // The start is quick because the corner only shows once it has come up.
            .bezier(startControlPoint: UnitPoint(x: 0.16, y: 0.10), endControlPoint: UnitPoint(x: 0.5, y: 0.96))
        )
    }

    var body: some View {
        if let form = run.formPicture {
            let frame = run.formFrame
            ZStack(alignment: .topLeading) {
                // An iPad fades the form's own shade beside the page.
                if frame.width >= window.width {
                    Color.paeoniaShadow.paeoniaShade(.medium).opacity(1 - MemoryMomentScore.share(time, of: 0...0.45))
                }
                Color.white
                    .frame(width: window.width, height: window.height)
                    .colorEffect(
                        ShaderLibrary.memoryPageTurn(
                            .float4(frame.minX, frame.minY, frame.width, frame.height),
                            .float(form.corner), .float(turn), .float(min(frame.width * 0.17, 92)),
                            .color(.paeoniaPaper), .color(.paeoniaShadow), .image(form.image)
                        )
                    )
                    .opacity(1 - MemoryMomentScore.share(time, of: 1.0...1.12))
            }
        }
    }
}
