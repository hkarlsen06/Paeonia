import SwiftUI

/// The photo rises out of the form as a print, is laid on the memory's screen, and grows into the screen's own
/// photo. Without a photo, the words do the same on a sheet of the letters' pink paper.
struct MemoryPrintStage: View {
    let run: MemoryMomentRun
    let time: TimeInterval
    let window: CGSize
    let insets: EdgeInsets

    private typealias Score = MemoryMomentScore

    private var rise: CGFloat { share(of: Score.Print.rise, UnitPoint(x: 0.17, y: 0.72), UnitPoint(x: 0.28, y: 1)) }
    private var fall: CGFloat { share(of: Score.Print.fall, UnitPoint(x: 0.5, y: 0), UnitPoint(x: 0.45, y: 1)) }
    private var grow: CGFloat { share(of: Score.Print.grow, UnitPoint(x: 0.5, y: 0), UnitPoint(x: 0.16, y: 1)) }

    /// How high the print is held over the screen.
    private var lift: CGFloat { rise * (1 - fall) }

    /// Where Save is, at the bottom of the form.
    private var start: CGPoint {
        CGPoint(x: run.formFrame.midX, y: min(run.formFrame.maxY, window.height - insets.bottom) - 40)
    }

    var body: some View {
        Group {
            if let cover = run.photos.first {
                photos(cover)
            } else {
                sheet
            }
        }
        .compositingGroup()
        .opacity(1 - Score.share(time, of: Score.Print.leave))
    }

    private func share(of span: ClosedRange<TimeInterval>, _ first: UnitPoint, _ second: UnitPoint) -> CGFloat {
        Score.share(time, of: span, .bezier(startControlPoint: first, endControlPoint: second))
    }

    /// It is there, too faint to see, before it moves, so its first frame costs nothing.
    private func held(_ center: CGPoint, tilt: CGFloat) -> MemoryHeld {
        MemoryHeld(
            center: center, scale: Score.mix(Score.mix(0.16, 1.1, rise), 1, fall), tilt: tilt,
            lean: Score.mix(Score.mix(38, 9, rise), 0, fall), lift: lift,
            shadow: 1 - grow, opacity: max(Score.share(time, of: 0...0.08), 0.01)
        )
    }

    // MARK: Photos

    /// Where the whole photo ends up: the screen fills its frame with it, or shows it whole over a blurred copy.
    private func shown(_ image: CGSize) -> CGSize {
        let place = run.photoFrame.size
        guard !MediaFit.fills(image, in: place), image.width > 0, image.height > 0 else { return place }
        let scale = min(place.width / image.width, place.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    private func printed(_ image: CGSize) -> CGSize {
        let aspect = min(max(image.width / max(image.height, 1), 0.7), 1.45)
        let side = min(window.width * 0.60, 380)
        return aspect < 1
            ? CGSize(width: side, height: side / aspect)
            : CGSize(width: side * 1.18, height: side * 1.18 / aspect)
    }

    private func photos(_ cover: UIImage) -> some View {
        let place = run.photoFrame
        let small = printed(cover.size)
        let end = shown(cover.size)
        let middle = CGPoint(x: place.midX, y: place.midY)
        // Clear of the bar's buttons, in the middle of what is left.
        let laid = CGPoint(x: middle.x, y: (insets.top + MemoryMomentStage.barHeight + place.maxY) / 2)
        let top = CGPoint(x: middle.x, y: laid.y + 6)
        let center = Score.mix(Score.mix(Score.mix(start, top, rise), laid, fall), middle, grow)
        return ZStack {
            if end != place.size {
                MemoryMomentBackdrop(photo: cover, size: place.size)
                    .position(middle)
                    .opacity(max(grow, 0.004))
            }
            ForEach(Array(run.photos.dropFirst().enumerated().reversed()), id: \.offset) { index, image in
                let side: CGFloat = index == 0 ? 1 : -1
                MemoryPrint(image: image, photo: small, border: 9)
                    .rotationEffect(.degrees(Score.mix(side * 13, side * 5, fall) * (1 - grow * 0.8)))
                    .offset(x: side * Score.mix(22, 9, fall), y: Score.mix(12, 5, fall))
                    .modifier(held(center, tilt: 0))
                    .opacity(1 - Score.share(time, of: 1.08...1.24))
            }
            // The paper is gone before the photo reaches the sides, or it would end as a thin line.
            MemoryPrint(
                image: cover, photo: Score.mix(small, end, grow),
                border: 9 * (1 - Score.share(time, of: 0.96...1.14))
            )
            .modifier(held(center, tilt: Score.mix(Score.mix(-13, 3.5, rise), -1.8, fall) * (1 - grow)))
        }
    }

    // MARK: Words

    /// Held and laid a little smaller than the screen has them, so the whole sheet shows. As it grows to their size
    /// the screen comes through the paper from the top, and every line is either ink or light, never between.
    private var sheet: some View {
        let edge = PaeoniaSpacing.space20
        let page = run.wordsFrame
        let size = CGSize(width: page.width + 2 * edge, height: page.height + 2 * edge)
        let laid = CGPoint(x: page.midX, y: page.midY + 10)
        let top = CGPoint(x: page.midX, y: laid.y + 34)
        let end = CGPoint(x: page.midX, y: page.midY)
        let center = Score.mix(Score.mix(Score.mix(start, top, rise), laid, fall), end, grow)
        let through = Score.share(time, of: 0.98...1.36, .easeInOut)
        return ZStack {
            words(ink: 0, edge: edge, size: size)
                .mask { wipe(through, showsTop: true) }
            words(ink: 1, edge: edge, size: size)
                .background { PaeoniaPaper(cornerRadius: PaeoniaRadius.radius8) }
                .mask { wipe(through, showsTop: false) }
        }
        .scaleEffect(Score.mix(0.84, 1, grow))
        .modifier(held(center, tilt: Score.mix(Score.mix(-9, 2.6, rise), -1.4, fall) * (1 - grow)))
    }

    /// A note longer than the screen runs out below it.
    private func words(ink: CGFloat, edge: CGFloat, size: CGSize) -> some View {
        MemoryMomentWords(memory: run.memory, ink: ink)
            .padding(edge)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }

    private func wipe(_ share: CGFloat, showsTop: Bool) -> some View {
        let soft: CGFloat = 0.22
        let edge = share * (1 + soft) - soft
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(showsTop ? 1 : 0), location: edge),
                .init(color: .white.opacity(showsTop ? 0 : 1), location: edge + soft),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
}

/// A print in the air: how it is turned, and the shadow it throws on the screen.
private struct MemoryHeld: ViewModifier {
    let center: CGPoint
    let scale: CGFloat
    let tilt: CGFloat
    let lean: CGFloat
    let lift: CGFloat
    let shadow: CGFloat
    let opacity: CGFloat

    func body(content: Content) -> some View {
        content
            .compositingGroup()
            .shadow(
                color: .paeoniaShadow.paeoniaShade(.strong).opacity(shadow), radius: 3 + 24 * lift, y: 2 + 26 * lift
            )
            .rotation3DEffect(.degrees(lean), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotationEffect(.degrees(tilt))
            .scaleEffect(scale)
            .opacity(opacity)
            .position(center)
    }
}

/// A photo with an even edge of the letters' paper.
private struct MemoryPrint: View {
    let image: UIImage
    let photo: CGSize
    let border: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: photo.width, height: photo.height)
            .clipShape(.rect(cornerRadius: border * 0.22))
            .padding(border)
            .background { PaeoniaPaper(cornerRadius: border * 0.45) }
            .accessibilityHidden(true)
    }
}
