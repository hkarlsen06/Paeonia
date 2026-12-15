import AVFoundation
import CoreImage
import os

/// The moving part of a photo of the call, which makes it a Live Photo. It runs from `before` the
/// shutter to `after` it, of the same stage as the photo (`CallPhotoLayout`), with the call's sound
/// (`CallSoundHistory`). It runs on a fixed timeline of `framesPerSecond`, and each video shows its
/// latest frame at or before each time.
nonisolated enum CallMotion {
    static let before: TimeInterval = 1.5
    static let after: TimeInterval = 1.5
    /// The clip's longer side. Smaller than the photo, as the Photos app also does.
    static let longerSide = 720
    static let bitRate = 2_500_000
    static let framesPerSecond: TimeInterval = 15
    private static let timescale = CMTimeScale(framesPerSecond)
    /// Less than this and the photo stays still.
    static let shortest: TimeInterval = 0.5

    /// One video's frames, oldest first.
    struct Side: Sendable {
        let frames: [CallFrameHistory.Frame]
        let isMirrored: Bool

        /// The latest frame at or before `time`, or the first one while `time` is before them all.
        func frame(at time: TimeInterval) -> CallFrameHistory.Frame? {
            frames.last { $0.time <= time } ?? frames.first
        }
    }

    /// Writing usually takes well under a second.
    static let writingLimit: Duration = .seconds(5)

    /// Like `make(layout:sides:moment:sound:)`, but gives up after `writingLimit`, so a video encoder
    /// that never answers, as the simulator's does while it records the screen, cannot hold up the
    /// photo. A clip that finishes later is deleted.
    static func make(
        layout: CallPhotoLayout, sides: [CallStageVideo: Side], moment: ClosedRange<TimeInterval>,
        sound: CallSoundHistory.Piece?, within limit: Duration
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
                    let clip = await make(layout: layout, sides: sides, moment: moment, sound: sound)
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
        layout: CallPhotoLayout, sides: [CallStageVideo: Side], moment: ClosedRange<TimeInterval>,
        sound: CallSoundHistory.Piece?
    ) async -> PreparedVideo? {
        guard !sides.isEmpty, moment.upperBound - moment.lowerBound >= shortest else { return nil }
        // The photo's shape at the clip's longer side, with even sides, which 4:2:0 video needs.
        let scale = CGFloat(longerSide) / max(layout.size.width, layout.size.height)
        let size = CGSize(
            width: CGFloat(Int(layout.size.width * scale) & ~1),
            height: CGFloat(Int(layout.size.height * scale) & ~1)
        )
        guard size.width > 0, size.height > 0 else { return nil }
        let length = moment.upperBound - moment.lowerBound
        let timeline = Timeline(start: moment.lowerBound, count: Int(length * framesPerSecond) + 1)
        guard let folder = try? PrivateMediaWorkspace.directory() else { return nil }
        let url = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        do {
            try await write(layout: layout, sides: sides, timeline: timeline, size: size, to: url)
            try PrivateMediaWorkspace.protect(url)
            if let sound {
                let start = timeline.start
                try? await addSound(sound.samples(from: start, to: start + timeline.duration), to: url)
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
            durationMs: Int((timeline.duration * 1_000).rounded()),
            byteSize: byteSize
        )
    }

    /// The times of the clip's frames, from `start` every `1 / framesPerSecond`.
    private struct Timeline {
        let start: TimeInterval
        let count: Int

        var duration: TimeInterval { Double(count) / framesPerSecond }

        func time(of index: Int) -> TimeInterval {
            start + Double(index) / framesPerSecond
        }
    }

    private static func write(
        layout: CallPhotoLayout, sides: [CallStageVideo: Side], timeline: Timeline, size: CGSize, to url: URL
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
                try await append(layout: layout, sides: sides, timeline: timeline, size: size, to: receiver)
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
        writer.endSession(atSourceTime: lastTime + CMTime(value: 1, timescale: timescale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CallMotionError.writing }
    }

    /// Returns the time of the last frame.
    private static func append(
        layout: CallPhotoLayout,
        sides: [CallStageVideo: Side],
        timeline: Timeline,
        size: CGSize,
        to receiver: AVAssetWriterInput.PixelBufferReceiver
    ) async throws -> CMTime {
        let context = CIContext()
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var lastTime = CMTime.zero
        for index in 0..<timeline.count {
            try Task.checkCancellation()
            let time = CMTime(value: CMTimeValue(index), timescale: timescale)
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
            guard let buffer else { throw CallMotionError.writing }
            let images = sides.compactMapValues { side in
                side.frame(at: timeline.time(of: index)).map { upright($0, mirrored: side.isMirrored) }
            }
            let image = layout.composited(images, pixelSize: size)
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
}

extension CallMotion {
    static let soundBitRate = 64_000

    /// Adds `samples` to the clip as its sound, without encoding its video again.
    private static func addSound(_ samples: [Float], to url: URL) async throws {
        let folder = url.deletingLastPathComponent()
        let soundURL = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        let joinedURL = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: soundURL)
            try? FileManager.default.removeItem(at: joinedURL)
        }
        try writeSound(samples, to: soundURL)
        try PrivateMediaWorkspace.protect(soundURL)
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
        try PrivateMediaWorkspace.protect(joinedURL)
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
