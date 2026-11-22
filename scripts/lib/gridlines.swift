// Measures the alignment of captured developer scenarios for scripts/scenario-gridlines.
// It ports the gridlines skill's probe.js from the DOM to a screenshot and its
// accessibility frames: each label, icon and control is measured by its ink, not its
// frame, then grouped into rows per container. Lines are the edges that at least three
// rows share. A row that sits 2 to 6 points off a line is a MISS.
//
// scripts/scenario-gridlines compiles it and passes it the capture folders. Each holds
// tree.json and screen.png from the GridlinesCapture UI test, and gets guides.png with
// the lines drawn. The summary goes to stdout.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let tolerance = 1.0
let missRange = 2.0...6.0

struct Rect {
    var x, y, w, h: Double
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
}

enum Kind: String { case text, icon, box }

struct Item {
    let kind: Kind
    let ink: Rect
    let name: String
    let system: Bool
}

struct Node {
    let type: Int
    let frame: Rect
    let label: String
    let id: String
    let children: [Node]

    init(_ json: [String: Any]) {
        type = json["type"] as? Int ?? 0
        let f = json["frame"] as? [Double] ?? [0, 0, 0, 0]
        frame = Rect(x: f[0], y: f[1], w: f[2], h: f[3])
        label = json["label"] as? String ?? ""
        id = json["id"] as? String ?? ""
        children = (json["children"] as? [[String: Any]] ?? []).map(Node.init)
    }
}

// XCUIElement.ElementType raw values.
let skippedTypes: Set<Int> = [19, 25]  // keyboard, status bar
let systemTypes: Set<Int> = [21, 22]  // navigation bar, tab bar
let containerTypes: Set<Int> = [4, 5, 7, 8, 18, 26, 32]  // window, sheet, alert, dialog, popover, table, collection view
let controlTypes: Set<Int> = [9, 10, 12, 14, 16, 17, 37, 40, 41, 42, 45, 49, 50, 52, 79]

struct Bitmap {
    let width: Int
    let height: Int
    let scale: Double
    var pixels: [UInt8]

    init(_ image: CGImage, scale: Double) {
        width = image.width
        height = image.height
        self.scale = scale
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func colour(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }

    /// The most common colour on a ring just outside the rect, or nil when no colour
    /// covers half the ring, as over a photo or a gradient.
    func background(around r: Rect) -> (Int, Int, Int)? {
        var counts: [Int: Int] = [:]
        var samples: [Int: (Int, Int, Int)] = [:]
        var total = 0
        let x0 = max(0, Int((r.x * scale).rounded(.down)) - 2)
        let x1 = min(width - 1, Int((r.maxX * scale).rounded(.up)) + 1)
        let y0 = max(0, Int((r.y * scale).rounded(.down)) - 2)
        let y1 = min(height - 1, Int((r.maxY * scale).rounded(.up)) + 1)
        guard x0 < x1, y0 < y1 else { return nil }
        func add(_ x: Int, _ y: Int) {
            let c = colour(x, y)
            let key = (c.0 >> 3) << 10 | (c.1 >> 3) << 5 | (c.2 >> 3)
            counts[key, default: 0] += 1
            samples[key] = c
            total += 1
        }
        for x in x0...x1 { add(x, y0); add(x, y1) }
        for y in y0...y1 { add(x0, y); add(x1, y) }
        guard let (key, count) = counts.max(by: { $0.value < $1.value }), count * 2 >= total else { return nil }
        return samples[key]
    }

    /// The most common colour inside the rect, such as a button's fill.
    func dominant(in r: Rect) -> (Int, Int, Int) {
        var counts: [Int: Int] = [:]
        var samples: [Int: (Int, Int, Int)] = [:]
        let (x0, x1, y0, y1) = pixelBounds(r)
        for y in stride(from: y0, to: y1, by: 2) {
            for x in stride(from: x0, to: x1, by: 2) {
                let c = colour(x, y)
                let key = (c.0 >> 3) << 10 | (c.1 >> 3) << 5 | (c.2 >> 3)
                counts[key, default: 0] += 1
                samples[key] = c
            }
        }
        return counts.max { $0.value < $1.value }.flatMap { samples[$0.key] } ?? (0, 0, 0)
    }

    /// The edges of a filled shape inside `r`, found along its middle row.
    func box(in r: Rect, fill: (Int, Int, Int)) -> Rect? {
        let (x0, x1, y0, y1) = pixelBounds(r)
        let y = (y0 + y1) / 2
        guard x0 < x1, y < height else { return nil }
        let matches = { (x: Int) in (x..<min(x + 4, x1)).allSatisfy { distance(colour($0, y), fill) <= 6 } }
        guard let left = (x0..<x1).first(where: matches),
            let right = (x0..<x1).reversed().first(where: { x in
                (max(x0, x - 3)...x).allSatisfy { distance(colour($0, y), fill) <= 6 }
            })
        else { return nil }
        return Rect(x: Double(left) / scale, y: r.y, w: Double(right - left + 1) / scale, h: r.h)
    }

    func pixelBounds(_ r: Rect) -> (Int, Int, Int, Int) {
        (max(0, Int((r.x * scale).rounded())), min(width, Int((r.maxX * scale).rounded())),
         max(0, Int((r.y * scale).rounded())), min(height, Int((r.maxY * scale).rounded())))
    }

    /// The pixels inside `r` that differ from `bg`: their bounds and the runs of columns
    /// they form, split where at least `gap` points of background separate them, as
    /// between an icon and its label.
    func ink(in r: Rect, against bg: (Int, Int, Int), threshold: Int = 24, gap: Double = 8) -> (bounds: Rect, runs: [Rect])? {
        let (x0, x1, y0, y1) = pixelBounds(r)
        guard x0 < x1, y0 < y1 else { return nil }
        var top = [Int](repeating: Int.max, count: x1 - x0)
        var bottom = [Int](repeating: -1, count: x1 - x0)
        for y in y0..<y1 {
            let inked = (x0..<x1).filter { distance(colour($0, y), bg) > threshold }
            // A row of pixels inked across most of the width is a separator, not content.
            if inked.count * 10 > (x1 - x0) * 7, x1 - x0 > Int(60 * scale) { continue }
            for x in inked {
                top[x - x0] = min(top[x - x0], y)
                bottom[x - x0] = max(bottom[x - x0], y)
            }
        }
        var runs: [(Int, Int, Int, Int)] = []
        let gapPixels = Int(gap * scale)
        for column in 0..<(x1 - x0) where bottom[column] >= 0 {
            let x = column + x0
            if let last = runs.last, x - last.1 <= gapPixels {
                runs[runs.count - 1] = (last.0, x, min(last.2, top[column]), max(last.3, bottom[column]))
            } else {
                runs.append((x, x, top[column], bottom[column]))
            }
        }
        guard let first = runs.first, let last = runs.last else { return nil }
        func rect(_ run: (Int, Int, Int, Int)) -> Rect {
            Rect(x: Double(run.0) / scale, y: Double(run.2) / scale,
                 w: Double(run.1 - run.0 + 1) / scale, h: Double(run.3 - run.2 + 1) / scale)
        }
        let minY = runs.map(\.2).min() ?? first.2, maxY = runs.map(\.3).max() ?? first.3
        return (rect((first.0, last.1, minY, maxY)), runs.map(rect))
    }
}

func shortName(_ node: Node) -> String {
    let text = node.label.isEmpty ? node.id : node.label
    return String(text.replacingOccurrences(of: "\n", with: " ").prefix(24))
}

/// Walks the tree into containers of measurable items. Controls are measured whole, so a
/// button's own label inside the tree is not counted twice.
func collect(
    _ node: Node, window: Rect, bitmap: Bitmap, system: Bool,
    container: inout [Item], containers: inout [(Rect, [Item])]
) {
    if skippedTypes.contains(node.type) { return }
    let system = system || systemTypes.contains(node.type)
    if containerTypes.contains(node.type), node.frame.w > 120, node.frame.h > 24 {
        var inner: [Item] = []
        for child in node.children {
            collect(child, window: window, bitmap: bitmap, system: system, container: &inner, containers: &containers)
        }
        containers.append((node.frame, inner))
        return
    }
    let isControl = controlTypes.contains(node.type)
    if !node.children.isEmpty, !isControl {
        for child in node.children {
            collect(child, window: window, bitmap: bitmap, system: system, container: &container, containers: &containers)
        }
        return
    }
    let f = node.frame
    guard f.w >= 4, f.h >= 4, f.x >= window.x - 1, f.maxX <= window.maxX + 1,
        f.y >= window.y, f.maxY <= window.maxY, f.w < window.w - 2
    else { return }
    let kind: Kind
    switch node.type {
    case 48: kind = .text
    case 43:
        guard f.w <= 64, f.h <= 64 else { return }
        kind = .icon
    case _ where isControl: kind = .box
    default: return
    }
    container.append(contentsOf: measure(f, kind: kind, name: shortName(node), system: system, on: bitmap))
}

func contains(_ node: Node, label: String) -> Bool {
    node.label == label || node.children.contains { contains($0, label: label) }
}

func leafFrames(_ node: Node) -> [Rect] {
    node.children.isEmpty ? [node.frame] : node.children.flatMap(leafFrames)
}

func frames(of type: Int, in node: Node) -> [Rect] {
    (node.type == type ? [node.frame] : []) + node.children.flatMap { frames(of: type, in: $0) }
}

func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
    max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
}

/// Measures one element by its ink against the colour that fills most of its frame, which
/// is the background behind a label and the fill of a button. A control whose fill differs
/// from the colour around it is a box, and its contents are measured inside it too.
func measure(_ f: Rect, kind: Kind, name: String, system: Bool, on bitmap: Bitmap) -> [Item] {
    let fill = bitmap.dominant(in: f)
    if kind == .box, let ring = bitmap.background(around: f), distance(fill, ring) > 6,
        let box = bitmap.box(in: f, fill: fill)
    {
        return [Item(kind: .box, ink: box, name: name, system: system)]
            + runs(contents(of: box, fill: fill, on: bitmap), name: name, system: system)
    }
    guard let ink = bitmap.ink(in: f, against: fill) else { return [] }
    if kind == .box, f.w >= 60, f.h >= 28, abs(ink.bounds.x - f.x) <= 1, abs(ink.bounds.maxX - f.maxX) <= 1,
        let first = ink.runs.first, let last = ink.runs.last, first.h >= f.h - 2
    {
        // An outlined control: its border is the box, and the runs between are its contents.
        let box = Rect(x: first.x, y: f.y, w: last.maxX - first.x, h: f.h)
        return [Item(kind: .box, ink: box, name: name, system: system)]
            + runs(contents(of: box, fill: fill, on: bitmap), name: name, system: system)
    }
    let parts = runs(ink.runs, name: name, system: system)
    return kind == .icon ? parts.map { Item(kind: .icon, ink: $0.ink, name: name, system: system) } : parts
}

/// The runs of ink inside a box. Each run's width comes from the box's middle band, clear
/// of its rounded corners, and its height from the whole box. A run against the band's
/// sides is the shape's own border or shading.
func contents(of box: Rect, fill: (Int, Int, Int), on bitmap: Bitmap) -> [Rect] {
    let band = min(box.h * 0.3, 16)
    let inside = Rect(x: box.x + 3, y: box.y + band, w: box.w - 6, h: box.h - 2 * band)
    return (bitmap.ink(in: inside, against: fill)?.runs ?? [])
        .filter { $0.x > inside.x + 0.5 && $0.maxX < inside.maxX - 0.5 }
        .map { run in bitmap.ink(in: Rect(x: run.x, y: box.y + 1, w: run.w, h: box.h - 2), against: fill)?.bounds ?? run }
}

/// Splits an element's ink into its parts: a small run beside others is an icon or a
/// chevron, and the rest is text.
func runs(_ runs: [Rect], name: String, system: Bool) -> [Item] {
    runs.enumerated().map { index, run in
        let small = run.w <= 36 && run.h <= 36 && runs.count > 1
        let label = index == 0 ? name : "\(name) (\(index + 1))"
        return Item(kind: small ? .icon : .text, ink: run, name: label, system: system)
    }
}

/// One row's edges, in points from the container's sides. A box (a filled control or
/// card) has its own edges, and the content inside or beside it has the text edges.
struct RowEdge {
    var y: Double
    var lead: Double?
    var leadName = ""
    var right: Double?
    var rightName = ""
    var trailCentre: Double?
    var boxLeft: Double?
    var boxRight: Double?
    var boxName = ""
    var label: Double?
    var labelName = ""
    var iconCentre: Double?
    var centreSpread = 0.0
    var system = false
    var centred = false
}

struct Line { let px: Double; let count: Int }

struct Miss {
    let y: Double
    let edge: String
    let px: Double
    let line: Double
    let item: String
}

/// Edge values that at least `minimum` rows share, most shared first. A value joins a
/// group when it is within the tolerance of the group's mean, so a slow drift of
/// half-point steps does not chain into one line, and the line is the group's median.
func lines(_ values: [Double], minimum: Int) -> [Line] {
    var clusters: [[Double]] = []
    for v in values.sorted() {
        if let last = clusters.last, abs(v - last.reduce(0, +) / Double(last.count)) <= tolerance {
            clusters[clusters.count - 1].append(v)
        } else {
            clusters.append([v])
        }
    }
    return clusters.filter { $0.count >= minimum }
        .map { Line(px: ($0[$0.count / 2] * 2).rounded() / 2, count: $0.count) }
        .sorted { $0.count > $1.count }
}

func rowEdge(_ items: [Item], y: Double, in frame: Rect) -> RowEdge {
    var e = RowEdge(y: y)
    e.system = items.allSatisfy(\.system)
    let boxes = items.filter { $0.kind == .box }
    if let first = boxes.min(by: { $0.ink.x < $1.ink.x }), let last = boxes.max(by: { $0.ink.maxX < $1.ink.maxX }) {
        e.boxLeft = first.ink.x - frame.x
        e.boxRight = frame.maxX - last.ink.maxX
        e.boxName = first.name
    }
    let content = items.filter { $0.kind != .box }.sorted { $0.ink.x < $1.ink.x }
    guard let first = content.first, let last = content.max(by: { $0.ink.maxX < $1.ink.maxX }) else { return e }
    e.lead = first.ink.x - frame.x
    e.leadName = first.name
    // Ragged text has no trailing edge. Chevrons, buttons, counts and short values do.
    if last.kind != .text || last.ink.w < 60 {
        e.right = frame.maxX - last.ink.maxX
        e.rightName = last.name
        e.trailCentre = frame.maxX - last.ink.midX
    }
    if first.kind == .icon, let next = content.dropFirst().first(where: { $0.kind == .text }),
        next.ink.x - first.ink.maxX <= 24
    {
        e.label = next.ink.x - frame.x
        e.labelName = next.name
        e.iconCentre = first.ink.midX - frame.x
    }
    // Ink centres move with descenders and glyph shapes, so only filled boxes are compared.
    let centres = boxes.filter { $0.ink.h <= 64 }.map(\.ink.midY)
    e.centreSpread = (centres.max() ?? 0) - (centres.min() ?? 0)
    e.centred = content.count == 1 && boxes.isEmpty && first.ink.w < frame.w * 0.6
        && abs((first.ink.midX - frame.x) - frame.w / 2) <= 1.5
    return e
}

func analyse(_ items: [Item], in frame: Rect) -> (lines: [String: [Line]], misses: [Miss]) {
    var rows: [(cy: Double, items: [Item])] = []
    for item in items.sorted(by: { $0.ink.midY < $1.ink.midY }) {
        if let i = rows.firstIndex(where: { abs($0.cy - item.ink.midY) < 6 }) {
            rows[i].items.append(item)
        } else {
            rows.append((item.ink.midY, [item]))
        }
    }
    let edges = rows.map { rowEdge($0.items, y: $0.cy, in: frame) }
    let edged = edges.filter { !$0.centred }
    let reaching = edged.filter { ($0.right ?? .infinity) < frame.w / 4 }
    let found: [String: [Line]] = [
        "lead": lines(edged.compactMap(\.lead), minimum: 3),
        "box": lines(edged.compactMap(\.boxLeft), minimum: 2),
        "boxTrailing": lines(edged.compactMap(\.boxRight), minimum: 2),
        "label": lines(edged.compactMap(\.label), minimum: 2),
        "iconCentre": lines(edged.compactMap(\.iconCentre), minimum: 2),
        "trailing": lines(reaching.compactMap(\.right), minimum: 3),
        "trailCentre": lines(reaching.compactMap(\.trailCentre), minimum: 3),
    ]
    let near = { (v: Double, ls: [Line]) in ls.contains { abs($0.px - v) <= tolerance } }
    let all = { (keys: [String]) in keys.flatMap { found[$0] ?? [] } }
    var misses: [Miss] = []
    func check(_ e: RowEdge, _ edge: String, _ v: Double?, _ item: String, on keys: [String], against key: String) {
        guard let v, !near(v, all(keys)) else { return }
        let candidates = (found[key] ?? []).filter { missRange.contains(abs($0.px - v)) && $0.count >= 3 }
        guard let line = candidates.min(by: { abs($0.px - v) < abs($1.px - v) }) else { return }
        misses.append(Miss(y: e.y, edge: edge, px: v, line: line.px, item: item))
    }
    // Two lines of one kind a few points apart are one line drawn twice: the smaller
    // group misses the larger.
    for key in ["lead", "label", "trailing", "box", "boxTrailing"] {
        let ls = found[key] ?? []
        for (i, a) in ls.enumerated() {
            for b in ls[(i + 1)...] where missRange.contains(abs(a.px - b.px)) && a.count >= b.count {
                misses.append(Miss(y: 0, edge: "\(key)-pair", px: b.px, line: a.px, item: "\(b.count) rows vs \(a.count) rows"))
            }
        }
    }
    for e in edged where !e.system {
        // Icons of different widths centre on their column instead of starting on a line.
        if e.iconCentre.map({ !near($0, found["iconCentre"] ?? []) }) ?? true {
            check(e, "leading", e.lead, e.leadName, on: ["lead", "label", "box"], against: "lead")
        }
        check(e, "box", e.boxLeft, e.boxName, on: ["box"], against: "box")
        check(e, "box-trailing", e.boxRight, e.boxName, on: ["boxTrailing"], against: "boxTrailing")
        check(e, "label", e.label, e.labelName, on: ["label"], against: "label")
        check(e, "icon-column", e.iconCentre, e.leadName, on: ["iconCentre"], against: "iconCentre")
        if let right = e.right, right < frame.w / 4, !near(e.trailCentre ?? -99, found["trailCentre"] ?? []) {
            check(e, "trailing", right, e.rightName, on: ["trailing", "boxTrailing"], against: "trailing")
        }
        if missRange.contains(e.centreSpread) {
            misses.append(Miss(y: e.y, edge: "vertical-centre", px: e.centreSpread, line: 0, item: "\(e.leadName) … \(e.rightName)"))
        }
    }
    return (found, misses)
}

func drawGuides(_ image: CGImage, scale: Double, containers: [(Rect, [String: [Line]], [Miss])], to url: URL) {
    let width = image.width, height = image.height
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    context.setLineWidth(1)
    context.setLineDash(phase: 0, lengths: [4, 3])
    func guide(_ x: Double, _ frame: Rect, _ r: Double, _ g: Double, _ b: Double, _ a: Double) {
        context.setStrokeColor(red: r, green: g, blue: b, alpha: a)
        context.move(to: CGPoint(x: x, y: frame.y))
        context.addLine(to: CGPoint(x: x, y: frame.maxY))
        context.strokePath()
    }
    for (frame, found, misses) in containers {
        for l in found["lead"] ?? [] { guide(frame.x + l.px, frame, 1, 0.35, 0.35, 0.95) }
        for l in found["label"] ?? [] { guide(frame.x + l.px, frame, 1, 0.35, 0.35, 0.95) }
        for l in found["box"] ?? [] { guide(frame.x + l.px, frame, 1, 0.35, 0.35, 0.5) }
        for l in found["iconCentre"] ?? [] { guide(frame.x + l.px, frame, 1, 0.35, 0.35, 0.35) }
        for l in found["trailing"] ?? [] { guide(frame.maxX - l.px, frame, 0.35, 0.78, 1, 0.95) }
        for l in found["boxTrailing"] ?? [] { guide(frame.maxX - l.px, frame, 0.35, 0.78, 1, 0.5) }
        for l in found["trailCentre"] ?? [] { guide(frame.maxX - l.px, frame, 1, 0.75, 0.24, 0.6) }
        context.setLineDash(phase: 0, lengths: [])
        context.setStrokeColor(red: 1, green: 0, blue: 1, alpha: 1)
        context.setLineWidth(1.5)
        for miss in misses {
            context.stroke(CGRect(x: frame.x + 2, y: miss.y - 12, width: frame.w - 4, height: 24))
        }
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 3])
    }
    guard let guides = context.makeImage(),
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, guides, nil)
    CGImageDestinationFinalize(destination)
}

func say(_ line: String) { fputs(line + "\n", stdout) }

func format(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

var totalMisses = 0
for path in CommandLine.arguments.dropFirst() {
    let folder = URL(fileURLWithPath: path)
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("tree.json")),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let source = CGImageSourceCreateWithURL(folder.appendingPathComponent("screen.png") as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        say("## \(folder.lastPathComponent)  (no capture)")
        continue
    }
    let w = json["window"] as? [Double] ?? [0, 0, 0, 0]
    let window = Rect(x: w[0], y: w[1], w: w[2], h: w[3])
    let bitmap = Bitmap(image, scale: Double(image.width) / window.w)
    var top: [Item] = []
    var nested: [(Rect, [Item])] = []
    let root = Node(json["tree"] as? [String: Any] ?? [:])
    // An unknown id opens the scenario catalog instead of a scenario.
    if contains(root, label: "Developer Scenarios") {
        say("## \(folder.lastPathComponent)  (unknown scenario, the catalog opened)")
        continue
    }
    collect(root, window: window, bitmap: bitmap, system: false, container: &top, containers: &nested)
    // Content that scrolled under the floating tab bar is hidden behind it.
    let tabBars = frames(of: 22, in: root)
    // A later window, such as the call bubble's, covers what is under its controls.
    let windows = root.children.filter { $0.type == 4 }
    let covers = windows.dropFirst().flatMap { leafFrames($0) }.filter { $0.w < window.w - 2 || $0.h < window.h - 2 }
    let underCover = { (item: Item) in
        covers.contains { cover in
            !(cover.x <= item.ink.x && cover.maxX >= item.ink.maxX && cover.y <= item.ink.y && cover.maxY >= item.ink.maxY)
                && item.ink.x < cover.maxX && item.ink.maxX > cover.x && item.ink.y < cover.maxY && item.ink.maxY > cover.y
        }
    }
    let hidden = { (item: Item) in
        !item.system && (underCover(item) || tabBars.contains { item.ink.maxY >= $0.y - 12 && item.ink.y <= $0.maxY })
    }
    top.removeAll(where: hidden)
    nested = nested.map { ($0.0, $0.1.filter { !hidden($0) }) }
    var drawn: [(Rect, [String: [Line]], [Miss])] = []
    say("## \(folder.lastPathComponent)")
    for (frame, items) in [(window, top)] + nested.reversed() where items.count >= 3 {
        let result = analyse(items, in: frame)
        drawn.append((frame, result.lines, result.misses))
        let summary = ["lead", "box", "iconCentre", "label", "trailing", "boxTrailing", "trailCentre"].compactMap { key -> String? in
            guard let ls = result.lines[key], !ls.isEmpty else { return nil }
            return "\(key) " + ls.map { "\(format($0.px))×\($0.count)" }.joined(separator: " ")
        }
        say("   container x\(format(frame.x)) y\(format(frame.y)) w\(format(frame.w))  " + summary.joined(separator: "  "))
        for m in result.misses {
            let line = m.edge == "vertical-centre" ? "spread" : "vs \(format(m.line))pt"
            say("   MISS \(m.edge.hasSuffix("-pair") ? "lines" : "y\(Int(m.y))") \(m.edge): \(format(m.px))pt \(line)  \(m.item)")
        }
        totalMisses += result.misses.count
    }
    drawGuides(image, scale: bitmap.scale, containers: drawn, to: folder.appendingPathComponent("guides.png"))
}
say("\(totalMisses) misses in \(CommandLine.arguments.count - 1) scenarios")
