import PencilKit
import UIKit

/// The paint bucket. PencilKit has no fill, so a fill is one ordinary stroke:
/// a wide line across the filled area's bounds, clipped by a mask to the area
/// itself. It saves, syncs, erases, and undoes like any other stroke.
///
/// The pixel work runs on the main thread when the person taps, and in debug
/// builds too, so it uses plain loops over raw memory. Written with arrays,
/// closures, and sets, one fill took over two seconds on an iPad in a debug build.
nonisolated enum DrawingFloodFill {
    /// The drawing is read at up to this many pixels per point. Higher gives
    /// smoother edges and a bigger mask.
    static let maxPixelsPerPoint: CGFloat = 2
    /// The most pixels read along one side, so a big iPad canvas costs about
    /// what a phone does.
    static let maxPixelsPerSide: CGFloat = 1_000
    /// How far a pixel's color may be from the tapped pixel's and still fill,
    /// per channel out of 255. Lets the fill take in the soft edge of a line.
    static let tolerance = 96
    /// The fill grows this many pixels past the area, under the rest of the
    /// line's soft edge, so no light seam shows between the fill and the line.
    static let growPixels = 1

    /// Pixel states while filling.
    private static let unvisited: UInt8 = 0
    private static let blocked: UInt8 = 1
    private static let filled: UInt8 = 2
    private static let edge: UInt8 = 3

    /// A stroke that fills the area around `point` on a square canvas of `side`
    /// points, or nil when the point is off the canvas.
    static func fillStroke(in drawing: PKDrawing, side: CGFloat, at point: CGPoint, color: UIColor) -> PKStroke? {
        guard side > 0 else {
            return nil
        }
        let scale = min(maxPixelsPerPoint, maxPixelsPerSide / side)
        let size = Int((side * scale).rounded())
        let seedX = Int(point.x * scale)
        let seedY = Int(point.y * scale)
        guard size > 0, (0..<size).contains(seedX), (0..<size).contains(seedY),
              let pixels = renderPixels(of: drawing, side: side, scale: scale, size: size)
        else {
            return nil
        }
        let (area, bounds) = fillAreaWithBounds(pixels: pixels, size: size, seed: seedY * size + seedX)
        guard let bounds,
              let mask = maskPath(area: area, size: size, scale: scale, rowRange: bounds.minRow...bounds.maxRow)
        else {
            return nil
        }
        return stroke(covering: mask.bounds, mask: mask, color: color)
    }

    // MARK: Pixels

    /// The drawing as premultiplied RGBA, top row first.
    private static func renderPixels(of drawing: PKDrawing, side: CGFloat, scale: CGFloat, size: Int) -> [UInt32]? {
        var image: UIImage?
        // The canvas draws in light mode, so its ink colors are the light ones.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: CGRect(x: 0, y: 0, width: side, height: side), scale: scale)
        }
        var pixels = [UInt32](repeating: 0, count: size * size)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress,
                      width: size,
                      height: size,
                      bitsPerComponent: 8,
                      bytesPerRow: size * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else {
                return false
            }
            if let cgImage = image?.cgImage {
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            }
            return true
        }
        return drawn ? pixels : nil
    }

    private struct FillBounds {
        var minRow: Int
        var maxRow: Int
        var minCol: Int
        var maxCol: Int
    }

    private struct TargetColor {
        let raw: UInt32
        let red: Int
        let green: Int
        let blue: Int
        let alpha: Int

        init(_ pixel: UInt32) {
            raw = pixel
            red = Int(pixel & 0xFF)
            green = Int((pixel >> 8) & 0xFF)
            blue = Int((pixel >> 16) & 0xFF)
            alpha = Int((pixel >> 24) & 0xFF)
        }

        @inline(__always)
        func matches(_ pixel: UInt32) -> Bool {
            if pixel == raw { return true }
            let deltaR = Int(pixel & 0xFF) - red
            if deltaR < -tolerance || deltaR > tolerance { return false }
            let deltaG = Int((pixel >> 8) & 0xFF) - green
            if deltaG < -tolerance || deltaG > tolerance { return false }
            let deltaB = Int((pixel >> 16) & 0xFF) - blue
            if deltaB < -tolerance || deltaB > tolerance { return false }
            let deltaA = Int((pixel >> 24) & 0xFF) - alpha
            return deltaA >= -tolerance && deltaA <= tolerance
        }
    }

    private struct PixelSpan {
        let first: Int
        let last: Int
    }

    /// Every pixel connected to `seed` whose color is close to the seed's, then
    /// grown by `growPixels`. Filled pixels hold `filled`.
    static func fillArea(pixels: [UInt32], size: Int, seed: Int) -> [UInt8] {
        fillAreaWithBounds(pixels: pixels, size: size, seed: seed).area
    }

    private static func fillAreaWithBounds(
        pixels: [UInt32],
        size: Int,
        seed: Int
    ) -> (area: [UInt8], bounds: FillBounds?) {
        var area = [UInt8](repeating: unvisited, count: pixels.count)
        var bounds: FillBounds?
        pixels.withUnsafeBufferPointer { pixels in
            area.withUnsafeMutableBufferPointer { area in
                guard let pixels = pixels.baseAddress, let area = area.baseAddress else {
                    return
                }
                bounds = flood(area, pixels: pixels, size: size, seed: seed)
                if var currentBounds = bounds {
                    var edgeIndices: [Int] = []
                    for _ in 0..<growPixels {
                        grow(area, size: size, bounds: &currentBounds, edgeIndices: &edgeIndices)
                    }
                    bounds = currentBounds
                }
            }
        }
        return (area, bounds)
    }

    @inline(__always)
    private static func scanSpan(
        _ area: UnsafeMutablePointer<UInt8>,
        pixels: UnsafePointer<UInt32>,
        target: TargetColor,
        start: Int,
        rowBounds: PixelSpan
    ) -> PixelSpan {
        var left = start
        while left > rowBounds.first {
            let next = left - 1
            if area[next] != unvisited { break }
            if target.matches(pixels[next]) {
                left = next
            } else {
                area[next] = blocked
                break
            }
        }
        var right = start
        while right < rowBounds.last {
            let next = right + 1
            if area[next] != unvisited { break }
            if target.matches(pixels[next]) {
                right = next
            } else {
                area[next] = blocked
                break
            }
        }
        return PixelSpan(first: left, last: right)
    }

    /// Scanline flood fill evaluating pixel tolerance lazily on visited pixels only,
    /// avoiding a full-canvas pre-scan outside the filled region.
    private static func flood(
        _ area: UnsafeMutablePointer<UInt8>,
        pixels: UnsafePointer<UInt32>,
        size: Int,
        seed: Int
    ) -> FillBounds? {
        let target = TargetColor(pixels[seed])
        let count = size * size
        var bounds = FillBounds(minRow: size, maxRow: -1, minCol: size, maxCol: -1)
        var stack: [Int] = []
        stack.reserveCapacity(1_024)
        stack.append(seed)

        while let start = stack.popLast() {
            guard area[start] == unvisited else { continue }
            guard target.matches(pixels[start]) else {
                area[start] = blocked
                continue
            }
            let row = start / size
            let rowStart = row * size
            let span = scanSpan(
                area, pixels: pixels, target: target, start: start,
                rowBounds: PixelSpan(first: rowStart, last: rowStart + size - 1)
            )
            bounds.minRow = min(bounds.minRow, row)
            bounds.maxRow = max(bounds.maxRow, row)
            bounds.minCol = min(bounds.minCol, span.first - rowStart)
            bounds.maxCol = max(bounds.maxCol, span.last - rowStart)

            var index = span.first
            while index <= span.last {
                area[index] = filled
                index += 1
            }
            if rowStart > 0 {
                queueMatchingRuns(
                    area, pixels: pixels, target: target,
                    span: PixelSpan(first: span.first - size, last: span.last - size),
                    into: &stack
                )
            }
            if rowStart + size < count {
                queueMatchingRuns(
                    area, pixels: pixels, target: target,
                    span: PixelSpan(first: span.first + size, last: span.last + size),
                    into: &stack
                )
            }
        }
        return bounds.maxRow >= bounds.minRow ? bounds : nil
    }

    private static func queueMatchingRuns(
        _ area: UnsafeMutablePointer<UInt8>,
        pixels: UnsafePointer<UInt32>,
        target: TargetColor,
        span: PixelSpan,
        into stack: inout [Int]
    ) {
        var index = span.first
        var inRun = false
        while index <= span.last {
            if area[index] == unvisited {
                if target.matches(pixels[index]) {
                    if !inRun {
                        stack.append(index)
                        inRun = true
                    }
                } else {
                    area[index] = blocked
                    inRun = false
                }
            } else {
                inRun = false
            }
            index += 1
        }
    }

    /// Grows the filled area by one pixel up, down, left, and right, scanning only the
    /// tight bounding box around the filled region and updating only newly added edge pixels.
    private static func grow(
        _ area: UnsafeMutablePointer<UInt8>,
        size: Int,
        bounds: inout FillBounds,
        edgeIndices: inout [Int]
    ) {
        let startRow = max(0, bounds.minRow - 1)
        let endRow = min(size - 1, bounds.maxRow + 1)
        let startCol = max(0, bounds.minCol - 1)
        let endCol = min(size - 1, bounds.maxCol + 1)
        edgeIndices.removeAll(keepingCapacity: true)

        var row = startRow
        while row <= endRow {
            let rowStart = row * size
            var col = startCol
            while col <= endCol {
                let idx = rowStart + col
                if area[idx] != filled,
                   (col > 0 && area[idx - 1] == filled)
                   || (col < size - 1 && area[idx + 1] == filled)
                   || (row > 0 && area[idx - size] == filled)
                   || (row < size - 1 && area[idx + size] == filled) {
                    area[idx] = edge
                    edgeIndices.append(idx)
                    if row < bounds.minRow { bounds.minRow = row }
                    if row > bounds.maxRow { bounds.maxRow = row }
                    if col < bounds.minCol { bounds.minCol = col }
                    if col > bounds.maxCol { bounds.maxCol = col }
                }
                col += 1
            }
            row += 1
        }
        for idx in edgeIndices {
            area[idx] = filled
        }
    }

    // MARK: Stroke

    /// A rectangle of filled pixels: the run `start..<end` on the rows from
    /// `top` down to `bottom`, which stays 0 while the rectangle still grows.
    private struct OpenRect {
        var start: Int
        var end: Int
        var top: Int
        var bottom = 0
    }

    /// The filled area as rectangles in points: one per run of pixels in a
    /// row, with a run that repeats on the rows below merged into one taller
    /// rectangle.
    static func maskPath(
        area: [UInt8],
        size: Int,
        scale: CGFloat,
        rowRange: ClosedRange<Int>? = nil
    ) -> UIBezierPath? {
        var closed: [OpenRect] = []
        var openRects: [OpenRect] = []
        let firstRow = rowRange?.lowerBound ?? 0
        let lastRow = rowRange.map { min($0.upperBound + 1, size) } ?? size
        area.withUnsafeBufferPointer { area in
            for row in firstRow...lastRow {
                openRects = continueRects(openRects, onRow: row, area: area, size: size, closing: &closed)
            }
            if !openRects.isEmpty {
                _ = continueRects(openRects, onRow: lastRow + 1, area: area, size: size, closing: &closed)
            }
        }
        guard !closed.isEmpty else {
            return nil
        }
        let path = CGMutablePath()
        // PencilKit softens each rectangle's edges on its own, so two that only
        // touch leave a faint line between them. Each one reaches half a pixel
        // over and under, so the rectangles above and below overlap it.
        let overlap: CGFloat = 0.5
        for rect in closed {
            path.addRect(CGRect(
                x: CGFloat(rect.start) / scale,
                y: (CGFloat(rect.top) - overlap) / scale,
                width: CGFloat(rect.end - rect.start) / scale,
                height: (CGFloat(rect.bottom - rect.top) + 2 * overlap) / scale
            ))
        }
        return UIBezierPath(cgPath: path)
    }

    /// The rectangles open after `row`. A rectangle that no run on this row
    /// continues moves to `closed`. Both lists run left to right. The row past
    /// the last one has no runs, so it closes every rectangle.
    private static func continueRects(
        _ openRects: [OpenRect],
        onRow row: Int,
        area: UnsafeBufferPointer<UInt8>,
        size: Int,
        closing closed: inout [OpenRect]
    ) -> [OpenRect] {
        var nextRects: [OpenRect] = []
        var openIndex = 0
        var column = 0
        func closeOpenRect() {
            var rect = openRects[openIndex]
            rect.bottom = row
            closed.append(rect)
            openIndex += 1
        }
        while row < size, column < size {
            guard area[row * size + column] == filled else {
                column += 1
                continue
            }
            let start = column
            while column < size, area[row * size + column] == filled {
                column += 1
            }
            while openIndex < openRects.count,
                  openRects[openIndex].start < start
                  || (openRects[openIndex].start == start && openRects[openIndex].end < column) {
                closeOpenRect()
            }
            if openIndex < openRects.count, openRects[openIndex].start == start, openRects[openIndex].end == column {
                nextRects.append(openRects[openIndex])
                openIndex += 1
            } else {
                nextRects.append(OpenRect(start: start, end: column, top: row))
            }
        }
        while openIndex < openRects.count {
            closeOpenRect()
        }
        return nextRects
    }

    /// A line whose width covers `bounds`, run across its middle, clipped to `mask`.
    private static func stroke(covering bounds: CGRect, mask: UIBezierPath, color: UIColor) -> PKStroke {
        let width = max(bounds.width, bounds.height) + 2
        let points = [bounds.minX, bounds.maxX].map { x in
            PKStrokePoint(
                location: CGPoint(x: x, y: bounds.midY),
                timeOffset: 0,
                size: CGSize(width: width, height: width),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(.monoline, color: color),
            path: PKStrokePath(controlPoints: points, creationDate: Date()),
            transform: .identity,
            mask: mask
        )
    }
}
