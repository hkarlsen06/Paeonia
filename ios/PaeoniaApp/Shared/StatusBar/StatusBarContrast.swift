import CoreGraphics

/// Chooses between white and dark status bar text from how bright the picture behind it is, from
/// 0 to 1. In between the two limits the text stays as it is, and a change needs two measurements
/// in a row, so it never flickers while the light shifts or the phone moves.
nonisolated struct StatusBarContrast: Equatable {
    static let darkTextFrom = 0.6
    static let whiteTextBelow = 0.48

    private(set) var wantsDarkText = false
    private var hasMeasured = false
    private var isChanging = false

    /// The first measurement decides alone.
    mutating func measured(_ brightness: Double) {
        guard hasMeasured else {
            hasMeasured = true
            wantsDarkText = brightness >= (Self.darkTextFrom + Self.whiteTextBelow) / 2
            return
        }
        let differs = wantsDarkText ? brightness < Self.whiteTextBelow : brightness >= Self.darkTextFrom
        if differs, isChanging { wantsDarkText.toggle() }
        isChanging = differs && !isChanging
    }
}

/// How bright a picture looks where the status bar lies on it.
nonisolated enum PictureBrightness {
    private static let columns = 32
    private static let rows = 8

    /// Of `strip`, with all of `picture` at `frame`, cut to `visible`, and `overlay` over that. What
    /// neither covers is black, as on screen.
    static func of(
        _ picture: CGImage, at frame: CGRect, visible: CGRect, overlay: CGImage? = nil, strip: CGRect
    ) -> Double? {
        guard strip.width > 0, strip.height > 0,
              let context = CGContext(
                  data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
              )
        else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: columns, height: rows))
        context.interpolationQuality = .medium
        context.scaleBy(x: CGFloat(columns) / strip.width, y: CGFloat(rows) / strip.height)
        // A context counts from the bottom, and the screen from the top.
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.minX - strip.minX, y: strip.maxY - rect.maxY, width: rect.width, height: rect.height
            )
        }
        context.clip(to: flipped(visible))
        context.draw(picture, in: flipped(frame))
        if let overlay { context.draw(overlay, in: flipped(visible)) }
        guard let data = context.data else { return nil }
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: columns * rows)
        return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count) / 255
    }

    /// Of the part `region` of a camera frame's brightness plane, from 0 to 1 across the frame.
    static func of(
        plane: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int, region: CGRect
    ) -> Double? {
        let area = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !area.isEmpty, width > 0, height > 0 else { return nil }
        // Either side of the frame can be the screen's top, so both get the same number of samples.
        let side = 16
        var sum = 0
        for row in 0..<side {
            let y = Int((area.minY + area.height * (CGFloat(row) + 0.5) / CGFloat(side)) * CGFloat(height))
            for column in 0..<side {
                let x = Int((area.minX + area.width * (CGFloat(column) + 0.5) / CGFloat(side)) * CGFloat(width))
                sum += Int(plane.load(
                    fromByteOffset: min(y, height - 1) * bytesPerRow + min(x, width - 1), as: UInt8.self
                ))
            }
        }
        return Double(sum) / Double(side * side) / 255
    }
}
