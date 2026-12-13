import CoreGraphics
import XCTest

/// Measures text where it is drawn, the way `scripts/accessibility-contrast.swift` does: in an
/// element's frame, the most common colour is the background, and the most common of the colours
/// furthest from it is the text. Apple's contrast audit reads text through glass, gradients and the
/// tab bar, so the accessibility journeys trust this measurement over its verdict.
enum RenderedContrast {
    /// WCAG's minimum for body text. Large text needs only 3:1, but the frame doesn't say the size.
    static let minimum = 4.5

    @MainActor
    static func ratio(in frame: CGRect, of screenshot: XCUIScreenshot) -> Double? {
        let image = screenshot.image
        guard let cgImage = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let pixels = CGRect(
            x: frame.minX * image.scale, y: frame.minY * image.scale,
            width: frame.width * image.scale, height: frame.height * image.scale
        ).integral
        guard let crop = cgImage.cropping(to: pixels) else { return nil }
        let width = crop.width
        let height = crop.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var counts: [UInt32: Int] = [:]
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let color = UInt32(bytes[offset]) << 16 | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2])
            counts[color, default: 0] += 1
        }
        guard let background = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        let others = counts.filter { $0.key != background }
        let furthest = others.keys.map { contrast($0, background) }.max() ?? 1
        let text = others.filter { contrast($0.key, background) >= 1 + (furthest - 1) * 0.85 }
            .max(by: { $0.value < $1.value })?.key ?? background
        return contrast(text, background)
    }

    private static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let lighter = max(luminance(first), luminance(second))
        let darker = min(luminance(first), luminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func luminance(_ color: UInt32) -> Double {
        let channels = [color >> 16 & 0xFF, color >> 8 & 0xFF, color & 0xFF].map { Double($0) / 255 }
        return zip(channels, [0.2126, 0.7152, 0.0722]).reduce(0) { result, pair in
            let linear = pair.0 <= 0.04045 ? pair.0 / 12.92 : pow((pair.0 + 0.055) / 1.055, 2.4)
            return result + linear * pair.1
        }
    }
}
