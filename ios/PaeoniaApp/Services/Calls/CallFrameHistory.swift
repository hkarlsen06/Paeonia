import CoreVideo
import os
import VideoToolbox
@preconcurrency import LiveKitWebRTC

/// The last few seconds of one side's video, small and at most 15 frames a second, so a photo of
/// the call can move like a Live Photo (`CallMotion`). Each frame is copied, because the camera and
/// the decoder reuse a few buffers and drop frames while someone holds on to them.
nonisolated final class CallFrameHistory: @unchecked Sendable {
    struct Frame: @unchecked Sendable {
        /// `ProcessInfo.systemUptime` when the frame arrived.
        let time: TimeInterval
        let buffer: CVPixelBuffer
        let rotation: LKRTCVideoRotation
    }

    /// Long enough to reach from before the shutter to after it, once the moment after has passed.
    static let span: TimeInterval = CallMotion.before + CallMotion.after + 0.25
    static let minimumGap: TimeInterval = 1.0 / 15 - 0.005

    private let longerSide: Int
    private let frames = OSAllocatedUnfairLock(initialState: [Frame]())
    /// Only touched on WebRTC's render thread.
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var poolSize: (width: Int, height: Int) = (0, 0)

    init(longerSide: Int) {
        self.longerSide = longerSide
    }

    /// Called on WebRTC's render thread.
    func add(_ buffer: CVPixelBuffer, rotation: LKRTCVideoRotation, at time: TimeInterval) {
        if let last = frames.withLock({ $0.last?.time }), time - last < Self.minimumGap { return }
        guard let copy = scaledCopy(of: buffer) else { return }
        let frame = Frame(time: time, buffer: copy, rotation: rotation)
        frames.withLock { frames in
            frames.removeAll { time - $0.time > Self.span }
            frames.append(frame)
        }
    }

    func frames(from start: TimeInterval, through end: TimeInterval) -> [Frame] {
        frames.withLock { $0.filter { $0.time >= start && $0.time <= end } }
    }

    func clear() {
        frames.withLock { $0.removeAll() }
    }

    private func scaledCopy(of source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, Double(longerSide) / Double(max(width, height)))
        // Even sides, which 4:2:0 video needs.
        let size = (width: Int(Double(width) * scale) & ~1, height: Int(Double(height) * scale) & ~1)
        guard size.width > 0, size.height > 0, let pool = pool(size), let transfer = transferSession() else {
            return nil
        }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output,
              VTPixelTransferSessionTransferImage(transfer, from: source, to: output) == noErr
        else { return nil }
        return output
    }

    private func transferSession() -> VTPixelTransferSession? {
        if let transfer { return transfer }
        var created: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &created)
        transfer = created
        return created
    }

    private func pool(_ size: (width: Int, height: Int)) -> CVPixelBufferPool? {
        if let pool, poolSize == size { return pool }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: size.width,
            kCVPixelBufferHeightKey: size.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        pool = created
        poolSize = size
        return created
    }
}
