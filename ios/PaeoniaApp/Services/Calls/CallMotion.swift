import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import os

/// The moving part of a photo of the call, which makes it a Live Photo. It runs from
/// `before` the shutter to `after` it, of the partner's video with this person's camera in the
/// corner the way `CallPhoto` places it, with the call's sound (`CallSoundHistory`).
nonisolated enum CallMotion {
    static let before: TimeInterval = 1.5
    static let after: TimeInterval = 1.5
    /// The clip's longer side. Smaller than the photo, as the Photos app also does.
    static let longerSide = 720
    static let bitRate = 2_500_000
    /// Less than this and the photo stays still.
    static let shortest: TimeInterval = 0.5

    struct Side: Sendable {
        let frames: [CallFrameHistory.Frame]
        let isMirrored: Bool

        func keeping(_ moment: ClosedRange<TimeInterval>) -> Side {
            Side(frames: frames.filter { moment.contains($0.time) }, isMirrored: isMirrored)
        }
    }

    /// Writing usually takes well under a second.
    static let writingLimit: Duration = .seconds(5)

    /// Like `make(partner:own:corner:sound:)`, but gives up after `writingLimit`, so a video encoder that
    /// never answers, as the simulator's does while it records the screen, cannot hold up the
    /// photo. A clip that finishes later is deleted.
    static func make(
        partner: Side, own: Side?, corner: CallPreviewCorner, sound: CallSoundHistory.Piece?,
        within limit: Duration
    ) async -> PreparedVideo? {
        await withCheckedContinuation { (continuation: CheckedContinuation<PreparedVideo?, Never>) in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<PreparedVideo?, Never>?>(initialState: continuation)
            let finish: @Sendable (PreparedVideo?) -> Void = { clip in
                let waiter = waiting.withLock { waiter in
                    defer { waiter = nil }
                    return waiter
                }
                guard let waiter else {
                    clip.map { try? FileManager.default.removeItem(at: $0.fileURL) }
                    return
                }
                waiter.resume(returning: clip)
            }
            let writing = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
            let timer = Task {
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                writing.withLock { $0 }?.cancel()
                finish(nil)
            }
            writing.withLock { task in
                task = Task {
                    let clip = await make(partner: partner, own: own, corner: corner, sound: sound)
                    timer.cancel()
                    finish(clip)
                }
            }
        }
    }

    /// Writes the clip to a new file in the temporary folder. Nil when there were too few frames or
    /// writing failed, and the photo then saves without moving. A clip whose sound fails to add
    /// keeps moving without it.
    @concurrent
    static func make(
        partner: Side, own: Side?, corner: CallPreviewCorner, sound: CallSoundHistory.Piece?
    ) async -> PreparedVideo? {
        guard let first = partner.frames.first, let last = partner.frames.last,
              last.time - first.time >= shortest
        else { return nil }
        // The frame at the shutter, so a phone turned during the moment makes a clip the shape of the photo.
        let middleImage = upright(partner.frames[partner.frames.count / 2], mirrored: partner.isMirrored)
        let size = CGSize(
            width: CGFloat(Int(middleImage.extent.width) & ~1),
            height: CGFloat(Int(middleImage.extent.height) & ~1)
        )
        guard size.width > 0, size.height > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        do {
            try await write(partner: partner, own: own, corner: corner, size: size, to: url)
            if let sound {
                let duration = last.time - first.time + 1.0 / 15
                try? await addSound(sound.samples(from: first.time, to: first.time + duration), to: url)
            }
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        // The server refuses an empty or too large video, and then the whole memory with it.
        guard let byteSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
            .int64Value, byteSize > 0, byteSize <= MediaUpload.maxVideoByteSize
        else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return PreparedVideo(
            fileURL: url,
            width: Int(size.width),
            height: Int(size.height),
            durationMs: Int(((last.time - first.time + 1.0 / 15) * 1_000).rounded()),
            byteSize: byteSize
        )
    }

    private static func write(
        partner: Side, own: Side?, corner: CallPreviewCorner, size: CGSize, to url: URL
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        guard writer.canAdd(input) else { throw CallMotionError.writing }
        // Asking for a receiver adds the input.
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let stop = CallMotionStop(writer: writer)
        let lastTime: CMTime
        do {
            lastTime = try await withTaskCancellationHandler {
                try await append(partner: partner, own: own, corner: corner, size: size, to: receiver)
            } onCancel: {
                // `cancelWriting` waits for the writer's queue, which may be the one resuming this
                // task, so it runs elsewhere. It also ends an `append` that never returns.
                DispatchQueue.global(qos: .utility).async { stop.cancel() }
            }
        } catch {
            stop.cancel()
            throw error
        }
        // Taken before any finishing call, which a cancelled writer refuses with an exception.
        guard stop.beginFinishing() else { throw CancellationError() }
        guard writer.status == .writing else { throw writer.error ?? CallMotionError.writing }
        receiver.finish()
        writer.endSession(atSourceTime: lastTime + CMTime(value: 1, timescale: 15))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CallMotionError.writing }
    }

    /// Returns the time of the last frame.
    private static func append(
        partner: Side,
        own: Side?,
        corner: CallPreviewCorner,
        size: CGSize,
        to receiver: AVAssetWriterInput.PixelBufferReceiver
    ) async throws -> CMTime {
        let context = CIContext()
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        let start = partner.frames[0].time
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var lastTime = CMTime.invalid
        for frame in partner.frames {
            try Task.checkCancellation()
            let time = CMTime(seconds: frame.time - start, preferredTimescale: 600)
            guard !lastTime.isValid || time > lastTime else { continue }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
            guard let buffer else { throw CallMotionError.writing }
            let ownFrame = own.flatMap { side in
                side.frames.last { $0.time <= frame.time } ?? side.frames.first
            }
            let image = compose(
                upright(frame, mirrored: partner.isMirrored),
                own: ownFrame.map { upright($0, mirrored: own?.isMirrored ?? false) },
                corner: corner,
                size: size
            )
            // Core Image works in linear light, so the render converts to sRGB like the photo's.
            context.render(image, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: sRGB)
            // Nothing touches the buffer after the render, so the writer may have it.
            nonisolated(unsafe) let rendered = buffer
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: rendered), with: time)
            lastTime = time
        }
        return lastTime
    }

    /// A frame turned the way the sender held the phone, and mirrored the way the call screen
    /// shows it, with its corner at zero.
    private static func upright(_ frame: CallFrameHistory.Frame, mirrored: Bool) -> CIImage {
        var image = CIImage(cvPixelBuffer: frame.buffer).oriented(CallVideoFeed.orientation(of: frame.rotation))
        if mirrored {
            image = image.oriented(.upMirrored)
        }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// The partner's frame filling the clip, with this person's in `corner`. Core Image counts from
    /// the bottom left, so the photo's frame for it turns upside down.
    private static func compose(_ partner: CIImage, own: CIImage?, corner: CallPreviewCorner, size: CGSize) -> CIImage {
        let background = filled(partner, to: size)
        guard let own, own.extent.width > 0 else { return background }
        let fromTop = CallPhoto.insetFrame(own: own.extent.size, in: size, corner: corner)
        let inset = CGRect(
            x: fromTop.minX, y: size.height - fromTop.maxY, width: fromTop.width, height: fromTop.height
        )
        let placed = own
            .transformed(by: CGAffineTransform(
                scaleX: inset.width / own.extent.width, y: inset.height / own.extent.height
            ))
            .transformed(by: CGAffineTransform(translationX: inset.minX, y: inset.minY))
        let mask = CIFilter.roundedRectangleGenerator()
        mask.extent = inset
        mask.radius = Float(inset.width * CallPhoto.insetCornerShare)
        mask.color = .white
        let blend = CIFilter.blendWithAlphaMask()
        blend.inputImage = placed
        blend.backgroundImage = background
        blend.maskImage = mask.outputImage
        return (blend.outputImage ?? background).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Scaled to cover `size` and centred, for a frame whose shape changed during the clip.
    private static func filled(_ image: CIImage, to size: CGSize) -> CIImage {
        let scale = max(size.width / image.extent.width, size.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return scaled
            .transformed(by: CGAffineTransform(
                translationX: (size.width - scaled.extent.width) / 2,
                y: (size.height - scaled.extent.height) / 2
            ))
            .cropped(to: CGRect(origin: .zero, size: size))
    }
}

extension CallMotion {
    static let soundBitRate = 64_000

    /// Adds `samples` to the clip as its sound, without encoding its video again.
    private static func addSound(_ samples: [Float], to url: URL) async throws {
        let folder = FileManager.default.temporaryDirectory
        let soundURL = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        let joinedURL = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: soundURL)
            try? FileManager.default.removeItem(at: joinedURL)
        }
        try writeSound(samples, to: soundURL)
        let video = AVURLAsset(url: url)
        let sound = AVURLAsset(url: soundURL)
        let composition = AVMutableComposition()
        guard let videoTrack = try await video.loadTracks(withMediaType: .video).first,
              let soundTrack = try await sound.loadTracks(withMediaType: .audio).first,
              let joinedVideo = composition.addMutableTrack(
                  withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
              ),
              let joinedSound = composition.addMutableTrack(
                  withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else { throw CallMotionError.writing }
        let (duration, soundDuration) = try await (video.load(.duration), sound.load(.duration))
        try joinedVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
        try joinedSound.insertTimeRange(
            CMTimeRange(start: .zero, duration: min(duration, soundDuration)), of: soundTrack, at: .zero
        )
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CallMotionError.writing
        }
        try await export.export(to: joinedURL, as: .mp4)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: joinedURL)
    }

    private static func writeSound(_ samples: [Float], to url: URL) throws {
        guard let format = CallSoundHistory.format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw CallMotionError.writing }
        samples.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress { channel.update(from: base, count: pointer.count) }
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: CallSoundHistory.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: soundBitRate,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
        file.close()
    }
}

/// Cancels the writer once, and never after it started finishing, which would throw.
nonisolated private final class CallMotionStop: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let isDone = OSAllocatedUnfairLock(initialState: false)

    init(writer: AVAssetWriter) {
        self.writer = writer
    }

    func cancel() {
        guard beginFinishing() else { return }
        writer.cancelWriting()
    }

    /// False when the writer was already cancelled.
    func beginFinishing() -> Bool {
        isDone.withLock { isDone in
            defer { isDone = true }
            return !isDone
        }
    }
}

nonisolated enum CallMotionError: Error {
    case writing
}
