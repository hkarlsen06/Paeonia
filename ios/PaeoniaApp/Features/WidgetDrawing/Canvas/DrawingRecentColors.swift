import Observation
import PencilKit
import UIKit

/// An ink color as 8-bit sRGB in light mode. The color row compares colors at
/// this precision, so a color read back from a stroke or picked again matches
/// itself and the palette.
struct DrawingColor: Hashable, Codable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    /// The fixed palette's colors, which the row never shows twice.
    static let palette = Set(WidgetDrawingColorChoice.palette.compactMap { DrawingColor($0.uiColor.cgColor) })

    init?(_ color: CGColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor.paeoniaDrawingColor(from: color).getRed(&red, green: &green, blue: &blue, alpha: nil) else {
            return nil
        }
        self.red = Self.quantized(red)
        self.green = Self.quantized(green)
        self.blue = Self.quantized(blue)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    var accessibilityName: String {
        UIColor(cgColor: cgColor).accessibilityName
    }

    private static func quantized(_ component: CGFloat) -> UInt8 {
        UInt8((min(max(component, 0), 1) * 255).rounded())
    }
}

/// The last custom colors this person picked in the system color picker,
/// newest first. Every canvas shares them. They stay on this phone and
/// sign-out clears them.
@Observable
final class DrawingRecentColors {
    static let shared = DrawingRecentColors()

    private static let limit = 3
    private static let extrasLimit = 5
    private static let key = "paeonia.drawing.recentColors"

    private(set) var colors: [DrawingColor]

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        colors = data.flatMap { try? JSONDecoder().decode([DrawingColor].self, from: $0) } ?? []
    }

    /// Moves the color to the front. A palette color is not kept, because the
    /// row already has it.
    func record(_ cgColor: CGColor) {
        guard let color = DrawingColor(cgColor), !DrawingColor.palette.contains(color) else { return }
        colors = Array(([color] + colors.filter { $0 != color }).prefix(Self.limit))
        if let data = try? JSONEncoder().encode(colors) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// Forgets the recent picks, for sign-out.
    func clearAll() {
        colors = []
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// The swatches between the palette and the custom color button, in row
    /// order. Up to five: the drawing's other colors in the order they first
    /// appeared, keeping the newest when there are too many, then the recent
    /// picks with the newest next to the button. Drawing with a color already
    /// on the row leaves the row as it was, and so does a color `shown` has.
    static func extras(recents: [DrawingColor], drawing: PKDrawing, shown: Set<DrawingColor>) -> [DrawingColor] {
        let picks = Array(recents.filter { !shown.contains($0) }.prefix(extrasLimit))
        var seenInks = Set<UIColor>()
        var drawingColors: [DrawingColor] = []
        for stroke in drawing.strokes where seenInks.insert(stroke.ink.color).inserted {
            guard let color = DrawingColor(stroke.ink.color.cgColor),
                  !shown.contains(color), !picks.contains(color), !drawingColors.contains(color)
            else { continue }
            drawingColors.append(color)
        }
        return drawingColors.suffix(extrasLimit - picks.count) + picks.reversed()
    }
}
