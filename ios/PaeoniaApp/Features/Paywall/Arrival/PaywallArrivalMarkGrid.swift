import simd
import SwiftUI

/// The mark's six pieces, each as a grid with a petal's rows and columns. A petal folds into a
/// piece by moving every point of its own grid to the same point of this one, so when all have
/// moved they show exactly the mark.
nonisolated enum PaywallArrivalMarkGrid {
    static let columns = 17
    static let rows = 49

    /// Row by row from the base, piece after piece, in the arrival's units with y up.
    static let points: [SIMD2<Float>] = PaeoniaMarkPaths.pieces.flatMap(grid)

    static let colors: [SIMD4<Float>] = PaeoniaMarkPaths.pieces.map { piece in
        let hex = piece.role.fillHex
        return SIMD4(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF), 255) / 255
    }

    static let pieceAngles: [Double] = PaeoniaMarkPaths.pieces.map { piece in
        let point = unit(piece.anchor)
        return atan2(Double(point.y), Double(point.x))
    }

    private static func unit(_ point: CGPoint) -> SIMD2<Float> {
        let bounds = PaeoniaMarkPaths.bounds
        let scale = PaywallArrivalScore.markWidth / bounds.width
        return SIMD2(Float((point.x - bounds.midX) * scale), Float((bounds.midY - point.y) * scale))
    }

    /// Where a piece's outline has its base and its tip, as shares of its length. Lines between
    /// the two sides that run from one to the other cover the piece without folding over.
    private static func ends(of piece: PaeoniaMarkPaths.Piece) -> (base: Double, tip: Double) {
        switch piece.role {
        case .sidePetal: (0, 0.3333)
        case .darkFold: (0.932, 0.5)
        case .lightPetal: (0.932, 0.479)
        }
    }

    private static func grid(of piece: PaeoniaMarkPaths.Piece) -> [SIMD2<Float>] {
        let outline = Outline(piece.path)
        let ends = ends(of: piece)
        let forward = (ends.tip - ends.base + 1).truncatingRemainder(dividingBy: 1)
        let sides = (0..<rows).map { row in
            let share = Double(row) / Double(rows - 1)
            return (unit(outline.point(at: ends.base + forward * share)),
                    unit(outline.point(at: ends.base - (1 - forward) * share)))
        }
        // The columns run the same way as a petal's, or the petal would turn inside out.
        let middle = sides[rows / 2]
        let across = middle.1 - middle.0
        let along = unit(outline.point(at: ends.tip)) - unit(outline.point(at: ends.base))
        let isMirrored = across.x * along.y - across.y * along.x < 0
        return sides.flatMap { side in
            let (left, right) = isMirrored ? (side.1, side.0) : side
            return (0..<columns).map { column in
                left + (right - left) * Float(column) / Float(columns - 1)
            }
        }
    }

    private struct Outline {
        private var points: [CGPoint] = []
        private var lengths: [Double] = [0]

        init(_ path: Path) {
            var corners: [CGPoint] = []
            var current = CGPoint.zero
            func add(_ end: CGPoint, _ point: (Double) -> CGPoint) {
                corners += (1...24).map { point(Double($0) / 24) }
                current = end
            }
            path.forEach { element in
                let from = current
                switch element {
                case let .move(to):
                    corners.append(to)
                    current = to
                case let .line(to):
                    add(to) { CGPoint(x: from.x + (to.x - from.x) * $0, y: from.y + (to.y - from.y) * $0) }
                case let .curve(to, first, second):
                    let curve = Bezier(from: from, first: first, second: second, to: to)
                    add(to, curve.point)
                case .quadCurve, .closeSubpath:
                    break
                }
            }
            points = corners
            for (index, point) in corners.enumerated() {
                let next = corners[(index + 1) % corners.count]
                lengths.append(lengths[index] + hypot(next.x - point.x, next.y - point.y))
            }
        }

        func point(at share: Double) -> CGPoint {
            guard let length = lengths.last, length > 0 else { return .zero }
            let distance = (share - floor(share)) * length
            let next = lengths.firstIndex { $0 > distance } ?? lengths.count - 1
            let start = points[next - 1]
            let end = points[next % points.count]
            let part = (distance - lengths[next - 1]) / max(lengths[next] - lengths[next - 1], .ulpOfOne)
            return CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
        }
    }

    private struct Bezier {
        let from, first, second, to: CGPoint

        func point(at share: Double) -> CGPoint {
            let rest = 1 - share
            let weights = (rest * rest * rest, 3 * rest * rest * share, 3 * rest * share * share)
            let last = share * share * share
            return CGPoint(
                x: weights.0 * from.x + weights.1 * first.x + weights.2 * second.x + last * to.x,
                y: weights.0 * from.y + weights.1 * first.y + weights.2 * second.y + last * to.y)
        }
    }
}
