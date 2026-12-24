import SwiftUI

/// The mark opening into a pink sheet over the canvas of the person's drawing. Each of its six
/// pieces stretches into one part of the sheet, until the parts meet and the sheet is whole.
/// The header's own sheet (`PaywallDrawingCover`) takes over and opens to show the drawing.
nonisolated struct PaywallArrivalUnfolding: Equatable, Sendable {
    struct Piece: Equatable, Sendable {
        let path: Path
        let role: PaeoniaMarkPaths.Role
    }

    let pieces: [Piece]
    /// 0 is the pieces' own pinks and 1 is the sheet's.
    let onePink: Double
    let sheet: CGRect
    let sheetOpacity: Double
}

private typealias Score = PaywallArrivalScore

extension PaywallArrivalUnfolding {
    /// Nil before the mark starts to open, and where the header has no canvas.
    nonisolated init?(at time: TimeInterval, in geometry: PaywallArrivalGeometry) {
        guard case let .canvas(sheet) = geometry.landing, time >= Score.unfoldStarts else { return nil }
        self.sheet = sheet
        onePink = Score.onePink(time)
        sheetOpacity = Score.sheet(time)
        guard sheetOpacity < 1 else {
            pieces = []
            return
        }
        let mark = PaywallArrivalTimeline.canvasFlight(to: sheet, at: time, on: ArrivalStage(geometry))
        let unit = mark.scale * PaeoniaMarkPaths.bounds.width / Score.markWidth
        let open = Score.unfold(time)
        pieces = PaeoniaMarkPaths.pieces.indices.map { index in
            let points = zip(Self.markOutlines[index], Self.sheetOutlines[index]).map { from, to in
                CGPoint(
                    x: (mark.center.x + from.x * unit) * (1 - open) + (sheet.midX + to.x * sheet.width) * open,
                    y: (mark.center.y - from.y * unit) * (1 - open) + (sheet.midY - to.y * sheet.height) * open)
            }
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return Piece(path: path, role: PaeoniaMarkPaths.pieces[index].role)
        }
    }

    // MARK: - Outlines

    /// Out along one side of each piece and back along the other, with y up.
    private nonisolated static let markOutlines: [[CGPoint]] = PaeoniaMarkPaths.pieces.indices.map { index in
        let columns = PaywallArrivalMarkGrid.columns
        let rows = PaywallArrivalMarkGrid.rows
        func side(_ column: Int) -> [CGPoint] {
            (0..<rows).map { row in
                let point = PaywallArrivalMarkGrid.points[(index * rows + row) * columns + column]
                return CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
            }
        }
        return side(0) + side(columns - 1).reversed()
    }

    /// The part of a sheet with sides of 1 that each piece opens into, point for point.
    private nonisolated static let sheetOutlines: [[CGPoint]] = PaeoniaMarkPaths.pieces.map { piece in
        let part = angles(of: piece)
        let middle = (part.lowerBound + part.upperBound) / 2
        // A piece's first side is the one counterclockwise from its middle.
        return side(from: part.upperBound, to: middle) + side(from: part.lowerBound, to: middle).reversed()
    }

    /// Degrees counterclockwise from the right. The right half is the left one turned half round,
    /// as in the mark.
    private nonisolated static func angles(of piece: PaeoniaMarkPaths.Piece) -> ClosedRange<Double> {
        let left: ClosedRange<Double> = switch piece.role {
        case .darkFold: 100...152
        case .sidePetal: 152...206
        case .lightPetal: 206...280
        }
        return piece.half == .left ? left : (left.lowerBound - 180)...(left.upperBound - 180)
    }

    /// From the middle of the sheet to its edge, then along the edge.
    private nonisolated static func side(from edge: Double, to middle: Double) -> [CGPoint] {
        let count = PaywallArrivalMarkGrid.rows
        let inside = count * 2 / 5
        return (0..<count).map { row in
            if row <= inside {
                let corner = onEdge(edge)
                let share = CGFloat(row) / CGFloat(inside)
                return CGPoint(x: corner.x * share, y: corner.y * share)
            }
            return onEdge(edge + (middle - edge) * Double(row - inside) / Double(count - 1 - inside))
        }
    }

    /// Where a line from the middle at `degrees` meets the edge, rounded corners included.
    private nonisolated static func onEdge(_ degrees: Double) -> CGPoint {
        let radius = DrawingCanvasShape.cornerRadius(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let dx = cos(degrees * .pi / 180)
        let dy = sin(degrees * .pi / 180)
        let straight = 0.5 / max(abs(dx), abs(dy))
        let inner = 0.5 - radius
        guard abs(dx) * straight > inner, abs(dy) * straight > inner else {
            return CGPoint(x: dx * straight, y: dy * straight)
        }
        let along = (abs(dx) + abs(dy)) * inner
        let reach = along + sqrt(max(along * along - 2 * inner * inner + radius * radius, 0))
        return CGPoint(x: dx * reach, y: dy * reach)
    }
}

extension GraphicsContext {
    func drawPaywallArrivalUnfolding(_ unfolding: PaywallArrivalUnfolding) {
        for piece in unfolding.pieces {
            fill(piece.path, with: .color(piece.role.fill.mix(with: PaywallDrawingCover.color, by: unfolding.onePink)))
        }
        guard unfolding.sheetOpacity > 0 else { return }
        var context = self
        context.opacity *= unfolding.sheetOpacity
        context.fill(DrawingCanvasShape().path(in: unfolding.sheet), with: .color(PaywallDrawingCover.color))
    }
}

/// The pink sheet the mark became, over the drawing in the header. It opens from the middle, as
/// the flower did.
struct PaywallDrawingCover: View, Animatable {
    static let color = PaeoniaMarkPaths.Role.lightPetal.fill

    /// 0 covers the whole drawing and 1 none of it.
    var opening: Double

    var animatableData: Double {
        get { opening }
        set { opening = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            // Soft at its edge, and past the corners when it is open.
            let edge = proxy.size.width * 0.3
            let reach = opening * (hypot(proxy.size.width, proxy.size.height) / 2 + edge)
            DrawingCanvasShape()
                .fill(Self.color)
                .mask {
                    RadialGradient(
                        colors: [.clear, .black], center: .center, startRadius: reach - edge, endRadius: reach)
                }
        }
        .opacity(opening < 1 ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
