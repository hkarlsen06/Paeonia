// Finds the video tiles in a call screenshot for scripts/call-tile-boxes. The background is
// the backdrop's colour that the seeds reach (the screenshot's edges unless --seed names
// points), and every large patch it leaves is a tile. Inside a tile, the small picture in a
// top corner is the rectangle that the strongest straight edges outline.
import CoreGraphics
import Foundation
import ImageIO

struct Box {
    var x, y, w, h: Int
    var ratio: Double { Double(w) / Double(h) }
    var maxX: Int { x + w }
    var maxY: Int { y + h }
}

struct Bitmap {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        let (w, h) = (width, height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    func colour(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }

    /// Turned a quarter, so a screenshot of a stage turned the other way reads as the person sees it.
    func turned(clockwise: Bool) -> Bitmap {
        var out = self
        out.width = height
        out.height = width
        for y in 0..<height {
            for x in 0..<width {
                let from = (y * width + x) * 4
                let to = clockwise
                    ? (x * out.width + (height - 1 - y)) * 4 : ((width - 1 - x) * out.width + y) * 4
                for c in 0..<4 { out.pixels[to + c] = pixels[from + c] }
            }
        }
        return out
    }
}

func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
    max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
}

/// The colours the stage's background can take: the call screen's plum mesh, or the black of a
/// phone's screen between FaceTime's tiles.
enum Backdrop: String {
    case plum
    case black

    func contains(_ c: (Int, Int, Int)) -> Bool {
        switch self {
        case .plum: max(c.0, c.1, c.2) <= 2 || (c.0 - c.1 >= 6 && c.2 - c.1 >= 4 && c.0 + 10 >= c.2)
        case .black: max(c.0, c.1, c.2) <= 10
        }
    }
}

/// The backdrop's area that `seeds` reach.
func background(_ image: Bitmap, seeds: [(Int, Int)], backdrop: Backdrop) -> [Bool] {
    var isBackground = [Bool](repeating: false, count: image.width * image.height)
    var queue: [Int] = []
    for (x, y) in seeds where x >= 0 && y >= 0 && x < image.width && y < image.height {
        guard backdrop.contains(image.colour(x, y)) else { continue }
        isBackground[y * image.width + x] = true
        queue.append(y * image.width + x)
    }
    var head = 0
    while head < queue.count {
        let i = queue[head]
        head += 1
        let (x, y) = (i % image.width, i / image.width)
        for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
            guard nx >= 0, ny >= 0, nx < image.width, ny < image.height else { continue }
            let n = ny * image.width + nx
            guard !isBackground[n], backdrop.contains(image.colour(nx, ny)) else { continue }
            isBackground[n] = true
            queue.append(n)
        }
    }
    return isBackground
}

/// The boxes of the patches the background leaves, largest first. A box keeps only the rows and
/// columns its patch fills at least a quarter of, so text that touches a tile, such as the status
/// bar's, doesn't stretch it, and a patch splits where it thins to less than that, so a button that
/// sits across the gap between two tiles doesn't join them.
func patches(_ image: Bitmap, background: [Bool], minimumShare: Double) -> [Box] {
    var label = [Bool](repeating: false, count: background.count)
    var boxes: [(Box, Int)] = []
    let minimum = Int(minimumShare * Double(background.count))
    for start in 0..<background.count where !background[start] && !label[start] {
        var stack = [start]
        var pixels: [(Int, Int)] = []
        label[start] = true
        while let i = stack.popLast() {
            let (x, y) = (i % image.width, i / image.width)
            pixels.append((x, y))
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                guard nx >= 0, ny >= 0, nx < image.width, ny < image.height else { continue }
                let n = ny * image.width + nx
                if !background[n] && !label[n] {
                    label[n] = true
                    stack.append(n)
                }
            }
        }
        for across in split(pixels, by: \.0, size: image.width) {
            for part in split(across, by: \.1, size: image.height) where part.count >= minimum {
                let (xs, ys) = (span(part, by: \.0, size: image.width), span(part, by: \.1, size: image.height))
                boxes.append((Box(x: xs.lowerBound, y: ys.lowerBound, w: xs.count, h: ys.count), part.count))
            }
        }
    }
    return boxes.sorted { $0.1 > $1.1 }.map(\.0)
}

/// How many of `pixels` share each value of `axis`.
private func counts(_ pixels: [(Int, Int)], by axis: KeyPath<(Int, Int), Int>, size: Int) -> [Int] {
    pixels.reduce(into: [Int](repeating: 0, count: size)) { $0[$1[keyPath: axis]] += 1 }
}

/// The lines along `axis` that `pixels` fill at least a quarter of the fullest one's.
private func span(_ pixels: [(Int, Int)], by axis: KeyPath<(Int, Int), Int>, size: Int) -> Range<Int> {
    let counts = counts(pixels, by: axis, size: size)
    let full = (counts.max() ?? 0) / 4
    let first = counts.firstIndex { $0 > full } ?? 0
    let last = counts.lastIndex { $0 > full } ?? 0
    return first..<(last + 1)
}

/// `pixels` in runs of lines along `axis` that each fill more than a quarter of the fullest one's.
private func split(_ pixels: [(Int, Int)], by axis: KeyPath<(Int, Int), Int>, size: Int) -> [[(Int, Int)]] {
    let counts = counts(pixels, by: axis, size: size)
    let full = (counts.max() ?? 0) / 4
    var run = [Int](repeating: -1, count: size)
    var runs = 0
    for line in 0..<size where counts[line] > full {
        runs += line > 0 && run[line - 1] >= 0 ? 0 : 1
        run[line] = runs - 1
    }
    var parts = [[(Int, Int)]](repeating: [], count: runs)
    for pixel in pixels where run[pixel[keyPath: axis]] >= 0 {
        parts[run[pixel[keyPath: axis]]].append(pixel)
    }
    return parts
}

/// A straight run of edge pixels: along `start..<end` at `at`.
struct Run {
    let at: Int
    let start: Int
    let end: Int
    var length: Int { end - start }
}

/// Runs of pixels where the colour jumps across the line, at least `minimum` long, allowing gaps
/// of two pixels. `horizontal` looks for edges between rows.
func runs(_ image: Bitmap, in box: Box, horizontal: Bool, minimum: Int, threshold: Int) -> [Run] {
    var found: [Run] = []
    let lines = horizontal ? (box.y + 1)..<(box.maxY - 1) : (box.x + 1)..<(box.maxX - 1)
    let along = horizontal ? box.x..<box.maxX : box.y..<box.maxY
    for line in lines {
        var start: Int?
        var last = -10
        func close() {
            if let s = start, last - s + 1 >= minimum { found.append(Run(at: line, start: s, end: last + 1)) }
            start = nil
        }
        for position in along {
            let jump = horizontal
                ? distance(image.colour(position, line - 1), image.colour(position, line + 1))
                : distance(image.colour(line - 1, position), image.colour(line + 1, position))
            guard jump >= threshold else { continue }
            if position - last > 3 { close() }
            if start == nil { start = position }
            last = position
        }
        close()
    }
    return found
}

/// The small picture in a top corner of `tile`: a top and a bottom edge of the same extent, with
/// a side edge at each end, starting in the tile's top half.
func inset(_ image: Bitmap, in tile: Box) -> Box? {
    // A dark picture over a dark sky has a weak edge, so a softer threshold tries again.
    insetBox(image, in: tile, threshold: 28) ?? insetBox(image, in: tile, threshold: 14)
}

private func insetBox(_ image: Bitmap, in tile: Box, threshold: Int) -> Box? {
    let horizontal = runs(image, in: tile, horizontal: true, minimum: tile.w / 12, threshold: threshold)
        .filter { $0.length < tile.w * 2 / 3 }
    let vertical = runs(image, in: tile, horizontal: false, minimum: tile.h / 25, threshold: threshold)
        .filter { $0.length < tile.h * 2 / 3 }
    let tops = horizontal.filter { $0.at < tile.y + tile.h / 2 }
    var best: (Box, Int)?
    for top in tops {
        let tolerance = max(4, top.length / 15)
        for bottom in horizontal where bottom.at > top.at + top.length / 4 && bottom.at < tile.y + tile.h * 4 / 5
            && abs(bottom.start - top.start) <= tolerance && abs(bottom.end - top.end) <= tolerance {
            let span = bottom.at - top.at
            let reach = top.length / 3
            func side(near x: Int, outward: Int) -> Run? {
                vertical.filter { run in
                    let offset = (run.at - x) * outward
                    return offset >= -2 && offset <= reach && run.start >= top.at - 3 && run.end <= bottom.at + 3
                        && run.length * 2 >= span
                }.max { $0.length < $1.length }
            }
            guard let left = side(near: top.start, outward: -1), let right = side(near: top.end, outward: 1)
            else { continue }
            let box = Box(x: left.at, y: top.at, w: right.at - left.at, h: span)
            guard box.w * box.h * 4 < tile.w * tile.h else { continue }
            let score = top.length + bottom.length + left.length + right.length
            if score > best?.1 ?? 0 { best = (box, score) }
        }
    }
    return best?.0
}

/// The radius in pixels of the rounded corner of `tile` at (`cx`, `cy`), where `inward` points into the tile:
/// the background's run along the diagonal from the corner is R(1 - 1/sqrt 2) long for a circular corner.
func cornerRadius(_ image: Bitmap, _ isBackground: [Bool], corner: (Int, Int), inward: (Int, Int)) -> Double {
    var run = 0
    while run < 400 {
        let (x, y) = (corner.0 + inward.0 * run, corner.1 + inward.1 * run)
        guard x >= 0, y >= 0, x < image.width, y < image.height, isBackground[y * image.width + x] else { break }
        run += 1
    }
    return Double(run) / (1 - 1 / 2.0.squareRoot())
}

/// What the rule asks of a tile's corner a distance `inset` (points, the larger of its two distances to the
/// screen's edges) from the screen's corner: the display's radius there, less the inset, never under `small`.
func concentricRadius(inset: Double, display: Double, small: Double) -> Double {
    inset < 0.5 ? display : max(small, display - inset)
}

// MARK: - Main

var arguments = Array(CommandLine.arguments.dropFirst())
var seeds: [(Int, Int)] = []
var turn: Bool?
var expect: String?
var backdrop = Backdrop.plum
var region: Box?
var files: [String] = []
var screenPoints: Double?
var displayRadius: Double?
var smallRadius = 31.0
var stripRatio: Double?
var insetRatio: Double?
func number(_ text: String) -> [Int] { text.split(separator: ",").compactMap { Int($0) } }
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--seed":
        let xy = number(arguments.removeFirst())
        seeds.append((xy[0], xy[1]))
    case "--region":
        let r = number(arguments.removeFirst())
        region = Box(x: r[0], y: r[1], w: r[2], h: r[3])
    case "--screen-points": screenPoints = Double(arguments.removeFirst())
    case "--display-radius": displayRadius = Double(arguments.removeFirst())
    case "--small-radius": smallRadius = Double(arguments.removeFirst()) ?? 31
    case "--strip": stripRatio = Double(arguments.removeFirst())
    case "--inset-ratio": insetRatio = Double(arguments.removeFirst())
    case "--turned": turn = arguments.removeFirst() == "cw"
    case "--expect": expect = arguments.removeFirst()
    case "--background": backdrop = Backdrop(rawValue: arguments.removeFirst()) ?? .plum
    default: files.append(argument)
    }
}

var failed = false
func check(_ name: String, _ value: Double, _ range: ClosedRange<Double>) {
    let ok = range.contains(value)
    failed = failed || !ok
    print(String(format: "  %@ %@: %.3f, wanted %.3f...%.3f", ok ? "PASS" : "FAIL", name, value,
                 range.lowerBound, range.upperBound))
}

for file in files {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        print("\(file): can't read")
        failed = true
        continue
    }
    var bitmap = Bitmap(image)
    if let region, let cropped = image.cropping(to: CGRect(x: region.x, y: region.y, width: region.w, height: region.h)) {
        bitmap = Bitmap(cropped)
    }
    if let turn { bitmap = bitmap.turned(clockwise: turn) }
    let edges = (0..<bitmap.width).flatMap { [($0, 2), ($0, bitmap.height - 3)] }
        + (0..<bitmap.height).flatMap { [(2, $0), (bitmap.width - 3, $0)] }
    let mask = background(bitmap, seeds: seeds.isEmpty ? edges : seeds, backdrop: backdrop)
    let tiles = patches(bitmap, background: mask, minimumShare: 0.02)
    print("\(file) (\(bitmap.width)x\(bitmap.height)\(turn.map { $0 ? ", turned clockwise" : ", turned anticlockwise" } ?? ""))")
    var found: [(Box, Box?)] = []
    for (index, tile) in tiles.enumerated() {
        let small = inset(bitmap, in: tile)
        found.append((tile, small))
        print(String(
            format: "  tile %d: x %d y %d %dx%d ratio %.3f, %.1f%% of the height, %.1f%% of the width",
            index + 1, tile.x, tile.y, tile.w, tile.h, tile.ratio,
            100 * Double(tile.h) / Double(bitmap.height), 100 * Double(tile.w) / Double(bitmap.width)))
        if let small {
            print(String(
                format: "    inset: x %d y %d %dx%d ratio %.3f", small.x, small.y, small.w, small.h, small.ratio))
        }
    }
    let largest = Array(found.prefix(2))
    switch expect {
    case "own":
        // The partner's wide strip, then this person's tall picture with its wide inset.
        guard largest.count == 2 else { print("  FAIL: fewer than two tiles"); failed = true; continue }
        let own = largest.max { $0.0.ratio > $1.0.ratio } ?? largest[0]
        let strip = largest.first { $0.0.x != own.0.x || $0.0.y != own.0.y } ?? largest[1]
        check("own tile ratio", own.0.ratio, 0.73...0.77)
        if turn == nil {
            check("own tile share of the height", Double(own.0.h) / Double(bitmap.height), 0.58...0.68)
        }
        check("partner strip ratio", strip.0.ratio, 1.28...1.38)
        if let small = own.1 { check("inset ratio", small.ratio, 1.28...1.38) } else {
            print("  FAIL inset: not found")
            failed = true
        }
    case "partner":
        // The partner's tall main picture first as seen, their wide one after it, and this person's
        // wide preview in a corner of one of them.
        guard largest.count == 2 else { print("  FAIL: fewer than two tiles"); failed = true; continue }
        let ordered = largest.sorted { abs($0.0.y - $1.0.y) > 20 ? $0.0.y < $1.0.y : $0.0.x < $1.0.x }
        check("main tile ratio", ordered[0].0.ratio, 0.73...0.77)
        check("other tile ratio", ordered[1].0.ratio, 1.28...1.38)
        if let preview = ordered.compactMap(\.1).first {
            check("own preview ratio", preview.ratio, 1.28...1.38)
        } else {
            print("  FAIL own preview: not found")
            failed = true
        }
    case "own-squares", "partner-squares":
        // While either phone is turned: two equal squares, side by side as seen on a turned screen and
        // stacked on an upright one, and the small picture (this person's inset or preview) square too.
        guard largest.count == 2 else { print("  FAIL: fewer than two tiles"); failed = true; continue }
        for (index, tile) in largest.enumerated() { check("tile \(index + 1) ratio", tile.0.ratio, 0.97...1.03) }
        let areas = largest.map { Double($0.0.w * $0.0.h) }
        check("tile area share of the larger", areas.min().map { $0 / (areas.max() ?? 1) } ?? 0, 0.97...1.0)
        if let (tile, small) = largest.compactMap({ tile, small in small.map { (tile, $0) } }).first {
            check(expect == "own-squares" ? "inset ratio" : "own preview ratio", small.ratio, 0.95...1.05)
            if expect == "own-squares" {
                // In a top corner of its tile: close to the top edge and to one side.
                let side = min(small.x - tile.x, tile.maxX - small.maxX)
                check("inset's gap to the tile's top over the tile's height", Double(small.y - tile.y) / Double(tile.h), 0...0.12)
                check("inset's gap to the nearer side over the tile's width", Double(side) / Double(tile.w), 0...0.12)
            }
        } else {
            print("  FAIL small picture: not found")
            failed = true
        }
    case "own-fill", "partner-fill":
        // Two pictures share an upright screen: the tiles run from the screen's top to its bottom and across
        // its width with one gap between them, the tall one 3:4, the other the strip this screen asked for.
        // Own: the partner's strip on top and this person's tall tile below. Partner: the other way round.
        guard largest.count == 2 else { print("  FAIL: fewer than two tiles"); failed = true; continue }
        let points = screenPoints ?? 402
        let scale = Double(bitmap.width) / points
        let ordered = largest.sorted { $0.0.y < $1.0.y }
        let (top, bottom) = (ordered[0], ordered[1])
        let (big, strip) = expect == "own-fill" ? (bottom, top) : (top, bottom)
        check("top tile's top edge, points from the screen's", Double(top.0.y) / scale, 0...0.5)
        check("bottom tile's bottom edge, points from the screen's", Double(bitmap.height - bottom.0.maxY) / scale, 0...0.5)
        for (name, tile) in [("top", top), ("bottom", bottom)] {
            check("\(name) tile's width over the screen's", Double(tile.0.w) / Double(bitmap.width), 0.99...1.0)
        }
        check("gap between the tiles, points", Double(bottom.0.y - top.0.maxY) / scale, 6...10)
        check("tall tile ratio", big.0.ratio, 0.73...0.77)
        if let stripRatio { check("strip ratio, wanted the screen's signalled one", strip.0.ratio, (stripRatio - 0.02)...(stripRatio + 0.02)) }
        if let insetRatio, let small = (expect == "own-fill" ? big.1 : strip.1) {
            check(expect == "own-fill" ? "inset ratio, wanted the partner's strip" : "own preview ratio, wanted the partner's strip",
                  small.ratio, (insetRatio - 0.04)...(insetRatio + 0.04))
        } else if insetRatio != nil {
            print("  FAIL small picture: not found")
            failed = true
        }
    default: break
    }
    if let displayRadius, let screenPoints = screenPoints ?? Optional(402.0) {
        // Every tile's four corners are concentric with the display: the display's radius on the screen's
        // corner, that less the inset a corner stands in from it, never under the gap's small radius.
        let scale = Double(bitmap.width) / screenPoints
        for (index, tile) in largest.enumerated() {
            let corners = [
                ("top left", (tile.0.x, tile.0.y), (1, 1), (tile.0.x, tile.0.y)),
                ("top right", (tile.0.maxX - 1, tile.0.y), (-1, 1), (bitmap.width - tile.0.maxX, tile.0.y)),
                ("bottom left", (tile.0.x, tile.0.maxY - 1), (1, -1), (tile.0.x, bitmap.height - tile.0.maxY)),
                ("bottom right", (tile.0.maxX - 1, tile.0.maxY - 1), (-1, -1),
                 (bitmap.width - tile.0.maxX, bitmap.height - tile.0.maxY)),
            ]
            for (name, at, inward, distances) in corners {
                let inset = Double(max(distances.0, distances.1)) / scale
                let wanted = concentricRadius(inset: inset, display: displayRadius, small: smallRadius)
                let measured = cornerRadius(bitmap, mask, corner: at, inward: inward) / scale
                check("tile \(index + 1) \(name) radius (points; \(String(format: "%.0f", inset)) in from the screen)",
                      measured, (wanted - 2.5)...(wanted + 2.5))
            }
        }
    }
}
exit(failed ? 1 : 0)
