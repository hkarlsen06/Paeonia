import CoreGraphics
import CoreImage
import Foundation
import simd

/// The carved grooves of the board top: their heights, the darker glaze that pools in
/// them, and the bump picture the light reads.
nonisolated extension LudoBoardArt {
    /// Shared CoreImage context so painting avoids compiling a fresh Metal/CI pipeline per call.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])
    private static let linearGraySpace = CGColorSpace(name: CGColorSpace.linearGray)
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)

    /// White where the board is flat, dark at the bottom of a groove, soft between.
    static func grooveHeights(viewer: BoardPlayer) -> CGImage? {
        let side = LudoSceneStyle.boardBumpSide
        guard let context = context(side: side, gray: true) else { return nil }
        let extent = CGFloat(half)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: -extent, y: -extent, width: extent * 2, height: extent * 2))
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(CGFloat(LudoSceneStyle.grooveWidth))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for square in squares(viewer: viewer) { context.stroke(square.rect) }
        for corner in 0..<4 {
            context.addPath(panel(yard(corner: corner, viewer: viewer)))
            context.strokePath()
            let role = LudoBoardGeometry.role(ofCorner: corner, viewer: viewer)
            guard role == .mine || role == .partner else { continue }
            for circle in spots(corner: corner, viewer: viewer) { context.strokeEllipse(in: circle) }
        }
        let home = homeRect
        context.strokeEllipse(in: home)
        context.move(to: CGPoint(x: home.minX, y: home.midY))
        context.addLine(to: CGPoint(x: home.maxX, y: home.midY))
        context.strokePath()
        guard let sharp = context.makeImage() else { return nil }
        let scale = Double(side) / Double(half * 2)
        let blurred = CIImage(cgImage: sharp)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(LudoSceneStyle.grooveSoftness) * scale)
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        return ciContext.createCGImage(
            blurred,
            from: blurred.extent,
            format: .L8,
            colorSpace: linearGraySpace
        )
    }

    /// The grooves as a picture to multiply the colors by: white on the flat, darker in a groove.
    /// Uses a direct 256-entry grayscale lookup table instead of allocating a CoreImage filter pass.
    static func pooled(_ grooves: CGImage) -> CGImage? {
        let width = grooves.width
        let height = grooves.height
        let count = width * height
        guard count > 0, let space = linearGraySpace else { return nil }
        var bytes = Data(count: count)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: space,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(grooves, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let floor = Double(1 - LudoSceneStyle.groovePooling)
        let scale = 1.0 - floor
        var lut = [UInt8](repeating: 0, count: 256)
        for idx in 0..<256 {
            let mapped = (floor + scale * (Double(idx) / 255.0)) * 255.0
            lut[idx] = UInt8(max(0, min(255, Int(mapped.rounded()))))
        }
        bytes.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            lut.withUnsafeBufferPointer { table in
                guard let lutPtr = table.baseAddress else { return }
                for idx in 0..<count {
                    ptr[idx] = lutPtr[Int(ptr[idx])]
                }
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// A normal map from the groove heights. Red runs along x and green toward the far
    /// edge, the directions the board top's mesh gives.
    static func bumps(from grooves: CGImage) -> CGImage? {
        let side = grooves.width
        var heights = [UInt8](repeating: 255, count: side * side)
        guard let reader = CGContext(
            data: &heights,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        reader.draw(grooves, in: CGRect(x: 0, y: 0, width: side, height: side))
        let normalData = normalPixelData(heights: heights, side: side)
        guard let space = srgbSpace,
              let provider = CGDataProvider(data: normalData as CFData)
        else { return nil }
        return CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// The bump picture's pixels, four bytes each, written directly into `Data`. Flat pixels
    /// (the ~85% of the board away from grooves) take a fast path with zero square roots.
    private static func normalPixelData(heights: [UInt8], side: Int) -> Data {
        let pixel = Float(half * 2) / Float(side)
        let strength = LudoSceneStyle.grooveDepth / (255 * 2 * pixel)
        var data = Data(count: side * side * 4)
        // Flat normal (0, 0, 1) encoded in RGBA as (128, 128, 255, 255), little-endian UInt32.
        let flatPixel: UInt32 = 0xFF_FF_80_80
        heights.withUnsafeBufferPointer { heightBuf in
            data.withUnsafeMutableBytes { normalRaw in
                guard let height = heightBuf.baseAddress,
                      let normalWords = normalRaw.baseAddress?.assumingMemoryBound(to: UInt32.self),
                      let normalBytes = normalRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                let last = side - 1
                for row in 0..<side {
                    let above = (row > 0 ? row - 1 : 0) * side
                    let here = row * side
                    let below = (row < last ? row + 1 : last) * side
                    for column in 0..<side {
                        let leftVal = height[here + (column > 0 ? column - 1 : 0)]
                        let rightVal = height[here + (column < last ? column + 1 : last)]
                        let upVal = height[above + column]
                        let downVal = height[below + column]
                        let pixelIndex = here + column
                        if leftVal == rightVal && upVal == downVal {
                            normalWords[pixelIndex] = flatPixel
                            continue
                        }
                        let across = Float(Int(leftVal) - Int(rightVal)) * strength
                        let along = Float(Int(downVal) - Int(upVal)) * strength
                        let invLen = 127.5 / (across * across + along * along + 1).squareRoot()
                        let offset = pixelIndex * 4
                        normalBytes[offset] = UInt8(max(0, min(255, Int(across * invLen + 127.5))))
                        normalBytes[offset + 1] = UInt8(max(0, min(255, Int(along * invLen + 127.5))))
                        normalBytes[offset + 2] = UInt8(max(0, min(255, Int(invLen + 127.5))))
                        normalBytes[offset + 3] = 255
                    }
                }
            }
        }
        return data
    }
}
