import SwiftUI

/// Where and how the mark is drawn, in the drawing context's points. Every `scale` is points
/// per SVG unit, `inward` and `slide` are in SVG units, and `blur` is in points.
nonisolated enum PaeoniaMarkPose: Equatable, Sendable {
    case apart(left: PaeoniaMarkHalfPose, right: PaeoniaMarkHalfPose)
    case assembled(PaeoniaMarkAssembledPose)

    static func fitting(_ rect: CGRect) -> PaeoniaMarkPose {
        .assembled(.init(
            center: CGPoint(x: rect.midX, y: rect.midY),
            scale: rect.width / PaeoniaMarkPaths.bounds.width
        ))
    }
}

nonisolated struct PaeoniaMarkAssembledPose: Equatable, Sendable {
    var center: CGPoint
    var scale: CGFloat
    var inward: CGFloat = 0
    var opacity: Double = 1
}

nonisolated struct PaeoniaMarkHalfPose: Equatable, Sendable {
    var center: CGPoint
    var scale: CGFloat
    var rotation: Angle = .zero
    var blur: CGFloat = 0
    var opacity: Double = 1
    var pieces: PaeoniaMarkPieces = .shown
}

nonisolated struct PaeoniaMarkPieces: Equatable, Sendable {
    struct Piece: Equatable, Sendable {
        var opacity: Double
        var scale: CGFloat
        var slide: CGVector
        static let shown = Piece(opacity: 1, scale: 1, slide: .zero)
    }

    var sidePetal: Piece
    var darkFold: Piece
    var lightPetal: Piece

    static let shown = PaeoniaMarkPieces(sidePetal: .shown, darkFold: .shown, lightPetal: .shown)
}

extension GraphicsContext {
    func drawPaeoniaMark(_ pose: PaeoniaMarkPose) {
        switch pose {
        case let .assembled(assembled):
            for half in PaeoniaMarkPaths.Half.allCases {
                drawHalf(half, transform: assembled.transform(of: half), opacity: assembled.opacity)
            }
        case let .apart(left, right):
            drawHalf(.left, apart: left)
            drawHalf(.right, apart: right)
        }
    }

    private func drawHalf(_ half: PaeoniaMarkPaths.Half, apart pose: PaeoniaMarkHalfPose) {
        drawHalf(half, transform: pose.transform(of: half), opacity: pose.opacity, blur: pose.blur, pieces: pose.pieces)
    }

    private func drawHalf(
        _ half: PaeoniaMarkPaths.Half,
        transform: CGAffineTransform,
        opacity: Double,
        blur: CGFloat = 0,
        pieces: PaeoniaMarkPieces = .shown
    ) {
        guard opacity > 0 else { return }
        if opacity >= 1, blur <= 0 {
            var context = self
            context.drawPieces(of: half, transform: transform, pieces: pieces)
            return
        }
        // Opacity and blur reach a layer as a whole only when they are set on the context that draws it.
        var group = self
        group.opacity *= opacity
        if blur > 0 { group.addFilter(.blur(radius: blur)) }
        group.drawLayer { layer in
            layer.drawPieces(of: half, transform: transform, pieces: pieces)
        }
    }

    private mutating func drawPieces(
        of half: PaeoniaMarkPaths.Half, transform: CGAffineTransform, pieces: PaeoniaMarkPieces
    ) {
        concatenate(transform)
        for piece in PaeoniaMarkPaths.pieces(of: half) {
            drawPiece(piece, state: pieces[piece.role])
        }
    }

    private func drawPiece(_ piece: PaeoniaMarkPaths.Piece, state: PaeoniaMarkPieces.Piece) {
        guard state.opacity > 0 else { return }
        var context = self
        if state != .shown {
            context.opacity *= state.opacity
            context.translateBy(x: state.slide.dx + piece.anchor.x, y: state.slide.dy + piece.anchor.y)
            context.scaleBy(x: state.scale, y: state.scale)
            context.translateBy(x: -piece.anchor.x, y: -piece.anchor.y)
        }
        context.fill(piece.path, with: .color(piece.role.fill))
    }
}

extension PaeoniaMarkAssembledPose {
    fileprivate nonisolated func transform(of half: PaeoniaMarkPaths.Half) -> CGAffineTransform {
        let own = PaeoniaMarkPaths.anchor(of: half)
        let other = PaeoniaMarkPaths.anchor(of: half == .left ? .right : .left)
        let length = hypot(other.x - own.x, other.y - own.y)
        let pull = length > 0 ? inward / 2 / length : 0
        let bounds = PaeoniaMarkPaths.bounds
        return CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX + (other.x - own.x) * pull, y: -bounds.midY + (other.y - own.y) * pull)
    }
}

extension PaeoniaMarkHalfPose {
    fileprivate nonisolated func transform(of half: PaeoniaMarkPaths.Half) -> CGAffineTransform {
        let anchor = PaeoniaMarkPaths.anchor(of: half)
        return CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: rotation.radians)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }
}

extension PaeoniaMarkPieces {
    fileprivate nonisolated subscript(role: PaeoniaMarkPaths.Role) -> Piece {
        switch role {
        case .sidePetal: sidePetal
        case .darkFold: darkFold
        case .lightPetal: lightPetal
        }
    }
}

extension PaeoniaMarkPaths {
    nonisolated static func outline(of pose: PaeoniaMarkAssembledPose) -> Path {
        var outline = Path()
        for half in Half.allCases {
            let transform = pose.transform(of: half)
            for piece in pieces(of: half) {
                outline.addPath(piece.path, transform: transform)
            }
        }
        return outline
    }
}

struct PaeoniaMarkView: View {
    var body: some View {
        Canvas { context, size in
            context.drawPaeoniaMark(.fitting(CGRect(origin: .zero, size: size)))
        }
        .aspectRatio(PaeoniaMarkPaths.bounds.width / PaeoniaMarkPaths.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
