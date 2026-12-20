import CoreGraphics
import SwiftUI

/// The colors of a game card's moving backdrop (`GameHubFluidBackdrop`), taken from the
/// picture on the card. There are always `count` of them, the most common color first.
/// The card's text reads on every one of them, because the type caps each color's
/// relative luminance at `maximumLuminance` when it is made.
nonisolated struct GameHubPalette: Hashable, Sendable {
    static let count = 4
    /// The status line, blush at 74 percent under the card's lightest plum shadow (25
    /// percent), keeps 4.5:1 on any hue at this luminance. White text gets 5.5:1.
    static let maximumLuminance: Float = 0.14

    let colors: [Color.Resolved]

    private init(capping colors: [Color.Resolved]) {
        self.colors = colors.map(Self.capped)
    }

    /// The pink and lavender of the room the daily question card shows, for a picture
    /// with too few colored pixels to choose from.
    static let fallback = GameHubPalette(capping: [
        PaeoniaPalette.pink, PaeoniaPalette.lavender, PaeoniaPalette.petalWarm, PaeoniaPalette.plumPressed,
    ].map { $0.resolve(in: EnvironmentValues()) })

    /// The colors of `images` together. Transparent, grayish and dark pixels don't count,
    /// and more saturated pixels count more. Each color is the average of one band of
    /// hues, at least 30 degrees from the others, made vivid enough for a dark backdrop.
    init(images: [CGImage]) {
        var bands = [HueBand](repeating: HueBand(), count: Self.bandCount)
        var scratch = [UInt8](repeating: 0, count: Self.side * Self.side * 4)
        for image in images {
            Self.accumulate(image: image, into: &bands, buffer: &scratch)
        }
        let total = bands.reduce(0) { $0 + $1.weight }
        guard total >= Self.minimumWeight else {
            self = .fallback
            return
        }
        var chosen: [Int] = []
        for band in bands.indices.sorted(by: { bands[$0].weight > bands[$1].weight }) {
            let isColorOfPicture = chosen.isEmpty || bands[band].weight >= total * Self.minimumShare
            guard chosen.count < Self.count, isColorOfPicture else { break }
            let isDistinct = chosen.allSatisfy { other in
                let distance = abs(other - band)
                return min(distance, Self.bandCount - distance) >= Self.minimumBandDistance
            }
            if isDistinct { chosen.append(band) }
        }
        var colors = chosen.map { Self.deepened(bands[$0].average) }
        // A picture with fewer hues fills the rest with deeper shades of its own colors,
        // so the backdrop shows no color the picture lacks.
        let found = colors.count
        for fill in 0 ..< Self.count - found {
            colors.append(Self.capped(colors[fill % found]).dimmed(by: [0.5, 0.3, 0.2][fill / found]))
        }
        self.init(capping: colors)
    }

    // MARK: - Reading the pixels

    private static let side = 48
    private static let bandCount = 24
    private static let minimumBandDistance = 2
    /// Below this share of the colored pixels, a hue is a speck, not a color of the picture.
    private static let minimumShare = 0.05
    /// One percent of the sample, counted as fully saturated pixels.
    private static let minimumWeight = Double(side * side) / 100
    private static let minimumSaturation = 0.72
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)

    private struct Pixel {
        let red, green, blue: Double
    }

    /// Draws `image` into a reusable 48×48 sRGB buffer and folds every opaque, colorful
    /// pixel directly into `bands` in a single pass with one HSB evaluation per pixel.
    private static func accumulate(image: CGImage, into bands: inout [HueBand], buffer: inout [UInt8]) {
        guard let space = srgbSpace else { return }
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            base.initializeMemory(as: UInt8.self, repeating: 0, count: raw.count)
            guard let context = CGContext(
                data: base, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return }
        let count = buffer.count
        let bandScale = Double(bandCount)
        let maxBand = bandCount - 1
        buffer.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var index = 0
            while index < count {
                let alphaByte = base[index + 3]
                if alphaByte >= 128 {
                    let invAlpha = 1.0 / Double(alphaByte)
                    let red = Double(base[index]) * invAlpha
                    let green = Double(base[index + 1]) * invAlpha
                    let blue = Double(base[index + 2]) * invAlpha
                    let high = max(red, max(green, blue))
                    if high >= 0.35 {
                        let low = min(red, min(green, blue))
                        let range = high - low
                        let saturation = range / high
                        if saturation >= 0.2 {
                            let sector: Double = if high == red {
                                (green - blue) / range
                            } else if high == green {
                                2.0 + (blue - red) / range
                            } else {
                                4.0 + (red - green) / range
                            }
                            var hue = (sector / 6.0).truncatingRemainder(dividingBy: 1.0)
                            if sector < 0 { hue += 1.0 }
                            let band = min(max(Int(hue * bandScale), 0), maxBand)
                            bands[band].weight += saturation
                            bands[band].red += red * saturation
                            bands[band].green += green * saturation
                            bands[band].blue += blue * saturation
                        }
                    }
                }
                index += 4
            }
        }
    }

    private struct HueBand {
        var weight = 0.0
        var red = 0.0
        var green = 0.0
        var blue = 0.0

        var average: Color.Resolved {
            Color.Resolved(
                colorSpace: .sRGB, red: Float(red / weight), green: Float(green / weight), blue: Float(blue / weight)
            )
        }
    }

    private struct HSB {
        let hue, saturation, brightness: Double

        init(_ pixel: Pixel) {
            let high = max(pixel.red, pixel.green, pixel.blue)
            let low = min(pixel.red, pixel.green, pixel.blue)
            let range = high - low
            brightness = high
            saturation = high > 0 ? range / high : 0
            guard range > 0 else {
                hue = 0
                return
            }
            let sector: Double = switch high {
            case pixel.red: (pixel.green - pixel.blue) / range
            case pixel.green: 2 + (pixel.blue - pixel.red) / range
            default: 4 + (pixel.red - pixel.green) / range
            }
            hue = (sector / 6).truncatingRemainder(dividingBy: 1) + (sector < 0 ? 1 : 0)
        }
    }

    // MARK: - Shaping the colors

    /// `color` made vivid enough for a dark backdrop, with a yellow hue turned to amber.
    /// Pastel colors darkened to the luminance cap look dusty, and yellow looks olive.
    private static func deepened(_ color: Color.Resolved) -> Color.Resolved {
        let hsb = HSB(Pixel(red: Double(color.red), green: Double(color.green), blue: Double(color.blue)))
        let isYellow = (35.0 / 360 ..< 90.0 / 360).contains(hsb.hue)
        let hue = isYellow ? 30.0 / 360 : hsb.hue
        let sat = max(hsb.saturation, minimumSaturation)
        let val = hsb.brightness
        let scaled = hue * 6.0
        let sector = Int(scaled.rounded(.down)) % 6
        let frac = scaled - scaled.rounded(.down)
        let low = val * (1.0 - sat)
        let falling = val * (1.0 - sat * frac)
        let rising = val * (1.0 - sat * (1.0 - frac))
        let (red, green, blue): (Double, Double, Double) = switch sector {
        case 0: (val, rising, low)
        case 1: (falling, val, low)
        case 2: (low, val, rising)
        case 3: (low, falling, val)
        case 4: (rising, low, val)
        default: (val, low, falling)
        }
        return Color.Resolved(colorSpace: .sRGB, red: Float(red), green: Float(green), blue: Float(blue))
    }

    /// `color` darkened, at the same hue and saturation, until its relative luminance is
    /// at most `maximumLuminance`. Scaling the linear light keeps the color's chroma.
    private static func capped(_ color: Color.Resolved) -> Color.Resolved {
        let luminance = color.relativeLuminance
        guard luminance > maximumLuminance else { return color }
        return color.dimmed(by: maximumLuminance / luminance)
    }
}

nonisolated extension Color.Resolved {
    /// The WCAG relative luminance, from 0 for black to 1 for white.
    var relativeLuminance: Float {
        0.2126 * max(0, linearRed) + 0.7152 * max(0, linearGreen) + 0.0722 * max(0, linearBlue)
    }

    /// The color with its light scaled by `factor`, from 0 to 1. Its luminance scales by the same factor.
    func dimmed(by factor: Float) -> Color.Resolved {
        var dimmed = self
        dimmed.linearRed = max(0, linearRed) * factor
        dimmed.linearGreen = max(0, linearGreen) * factor
        dimmed.linearBlue = max(0, linearBlue) * factor
        return dimmed
    }
}
