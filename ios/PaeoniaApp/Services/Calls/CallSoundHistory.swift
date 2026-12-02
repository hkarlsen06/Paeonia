import Accelerate
import AVFoundation
import os
@preconcurrency import LiveKitWebRTC

/// The last few seconds of the call's sound, so a photo of the call has sound like a Live Photo
/// (`CallMotion`). It keeps the call as both phones send it: the partner's sound as this phone
/// plays it, and this person's voice and shared screen as they are sent, so a muted microphone is
/// silent here too.
///
/// Each side keeps its newest samples, the last of them at the time its newest piece ends. A gap,
/// such as while the engine restarts, becomes silence. The partner's sound arrives as the remote
/// audio track's renderer, on WebRTC's playback thread, so that thread never waits on mixing.
nonisolated final class CallSoundHistory: NSObject, LKRTCAudioRenderer, @unchecked Sendable {
    static let shared = CallSoundHistory()

    static let sampleRate = 48_000.0
    static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
    /// How late a piece of sound can arrive after it ends. Engine taps deliver a tenth of a
    /// second at a time, the shortest iOS allows.
    static let latestArrival: TimeInterval = 0.25
    static let span = CallMotion.before + CallMotion.after + latestArrival + 0.5

    enum Side: CaseIterable {
        case partner, ownVoice, ownScreen

        /// A later piece means the sound stopped for a while. This phone's pieces carry the time
        /// they were recorded, so any gap is real. The partner's carry the time they arrived,
        /// which jumps by a playback cycle or more.
        var longestGap: TimeInterval {
            switch self {
            case .partner: 0.5
            case .ownVoice, .ownScreen: 0.02
            }
        }
    }

    /// Some sound and when it starts, by `ProcessInfo.systemUptime`.
    struct Piece: Sendable {
        let start: TimeInterval
        let samples: [Float]

        /// The samples from `from` up to `to`, with silence outside this piece.
        func samples(from: TimeInterval, to: TimeInterval) -> [Float] {
            let count = max(0, Int(((to - from) * sampleRate).rounded()))
            let offset = Int(((from - start) * sampleRate).rounded())
            return (0..<count).map { index in
                samples.indices.contains(offset + index) ? samples[offset + index] : 0
            }
        }
    }

    /// A side's newest samples in fixed storage that wraps around, so adding writes only the new
    /// samples and never moves the history.
    private struct Ring {
        private var storage: [Float] = []
        /// Every sample added since the ring was made. The newest is at `(written - 1) % capacity`.
        private(set) var written = 0
        /// When the newest sample ends.
        var end: TimeInterval = 0

        private var kept: Int { min(written, capacity) }

        mutating func append(_ samples: UnsafeBufferPointer<Float>, scaledBy volume: Float) {
            write(samples.count) { chunk, range in
                vDSP.multiply(volume, UnsafeBufferPointer(rebasing: samples[range]), result: &chunk)
            }
        }

        mutating func appendSilence(_ count: Int) {
            write(count) { chunk, _ in chunk.update(repeating: 0) }
        }

        /// The kept samples from `start`, up to `count` of them, and where they begin among those
        /// `count`. Nil when none are kept in that time.
        func part(from start: TimeInterval, count: Int) -> (offset: Int, samples: [Float])? {
            let first = Int(((start - end) * sampleRate).rounded()) + kept
            let (lower, upper) = (max(0, -first), min(count, kept - first))
            guard lower < upper else { return nil }
            let oldest = (written - kept + first + lower) % capacity
            let head = min(upper - lower, capacity - oldest)
            return (lower, Array(storage[oldest..<(oldest + head)]) + storage[0..<(upper - lower - head)])
        }

        /// `fill` puts the new samples in `range` into `chunk`. Only the newest `capacity` stay.
        private mutating func write(
            _ count: Int,
            _ fill: (_ chunk: inout UnsafeMutableBufferPointer<Float>, _ range: Range<Int>) -> Void
        ) {
            guard count > 0 else { return }
            if storage.isEmpty {
                storage = [Float](repeating: 0, count: capacity)
            }
            var next = max(0, count - capacity)
            written += next
            storage.withUnsafeMutableBufferPointer { storage in
                while next < count {
                    let position = written % capacity
                    let length = min(count - next, capacity - position)
                    var chunk = UnsafeMutableBufferPointer(rebasing: storage[position..<(position + length)])
                    fill(&chunk, next..<(next + length))
                    next += length
                    written += length
                }
            }
        }
    }

    /// What one side's thread uses to read its buffers, so it never allocates for them.
    private struct Intake {
        var converter: AVAudioConverter?
        var converted: AVAudioPCMBuffer?

        /// `buffer` as mono samples at `sampleRate`, valid until the next call.
        mutating func samples(of buffer: AVAudioPCMBuffer) -> UnsafeBufferPointer<Float>? {
            guard let format, buffer.frameLength > 0 else { return nil }
            let source = buffer.format
            if source.commonFormat == .pcmFormatFloat32, source.channelCount == 1, source.sampleRate == sampleRate,
               let channel = buffer.floatChannelData?[0] {
                converter = nil
                return UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            }
            if converter?.inputFormat != source {
                converter = AVAudioConverter(from: source, to: format)
            }
            let frames = AVAudioFrameCount((Double(buffer.frameLength) * sampleRate / source.sampleRate).rounded(.up))
            // A bigger buffer would take more of what the converter holds back.
            if converted?.frameCapacity != frames {
                converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
            }
            guard let converter, let converted else { return nil }
            var isConsumed = false
            let status = converter.convert(to: converted, error: nil) { _, inputStatus in
                if isConsumed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                isConsumed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, let channel = converted.floatChannelData?[0] else { return nil }
            return UnsafeBufferPointer(start: channel, count: Int(converted.frameLength))
        }
    }

    private struct Track {
        /// Only the side's own thread uses it.
        let intake = OSAllocatedUnfairLock(uncheckedState: Intake())
        let ring = OSAllocatedUnfairLock(initialState: Ring())
    }

    /// Each side has its own locks, so one side's thread never waits on another's, and only
    /// copies run under a ring's lock.
    private let tracks = Dictionary(uniqueKeysWithValues: Side.allCases.map { ($0, Track()) })

    func render(pcmBuffer: AVAudioPCMBuffer) {
        add(pcmBuffer, from: .partner)
    }

    /// `time` is when the piece ends. `volume` is how loud the partner heard it, and outside
    /// `heard` they heard nothing, such as while muted.
    func add(
        _ buffer: AVAudioPCMBuffer,
        from side: Side,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
        volume: Float = 1,
        heard: Range<TimeInterval>? = nil
    ) {
        guard let track = tracks[side] else { return }
        track.intake.withLockUnchecked { intake in
            guard let samples = intake.samples(of: buffer), !samples.isEmpty else { return }
            let start = time - Double(samples.count) / Self.sampleRate
            let heardSamples = heard.map { Self.indices($0, of: samples.count, from: start) } ?? samples.indices
            track.ring.withLockUnchecked { ring in
                if ring.written > 0, start - ring.end > side.longestGap {
                    ring.appendSilence(min(Int(((start - ring.end) * Self.sampleRate).rounded()), Self.capacity))
                }
                ring.appendSilence(heardSamples.lowerBound)
                ring.append(UnsafeBufferPointer(rebasing: samples[heardSamples]), scaledBy: volume)
                ring.appendSilence(samples.count - heardSamples.upperBound)
                ring.end = time
            }
        }
    }

    /// Which of `count` samples from `start` have their time in `times`.
    private static func indices(_ times: Range<TimeInterval>, of count: Int, from start: TimeInterval) -> Range<Int> {
        func first(atOrAfter time: TimeInterval) -> Int {
            let isReached = { (index: Int) in start + Double(index) / sampleRate >= time }
            var index = Int(min(max(((time - start) * sampleRate).rounded(.up), 0), Double(count)))
            // The estimate can be a sample off in floating point, so each sample's own time decides.
            while index > 0, isReached(index - 1) { index -= 1 }
            while index < count, !isReached(index) { index += 1 }
            return index
        }
        let lower = first(atOrAfter: times.lowerBound)
        return lower..<max(lower, first(atOrAfter: times.upperBound))
    }

    /// All sides mixed, from `start` up to `end`, with silence where a side has none. Nil when
    /// no side was heard in that time.
    func piece(from start: TimeInterval, to end: TimeInterval) -> Piece? {
        let count = Int(((end - start) * Self.sampleRate).rounded())
        guard count > 0 else { return nil }
        let parts = Side.allCases.compactMap { side in
            tracks[side]?.ring.withLock { $0.part(from: start, count: count) }
        }
        guard !parts.isEmpty else { return nil }
        var mixed = [Float](repeating: 0, count: count)
        for part in parts {
            for (index, sample) in part.samples.enumerated() {
                mixed[part.offset + index] += sample
            }
        }
        return Piece(start: start, samples: mixed.map(Self.limited))
    }

    /// Forgets the sound, such as when a call ends.
    func clear() {
        for track in tracks.values {
            track.ring.withLock { $0 = Ring() }
        }
    }

    private static let capacity = Int(span * sampleRate)
    private static let knee: Float = 0.8

    /// Two voices at their loudest together pass full scale, so the top bends under it instead of
    /// clipping. Below `knee` the sound is untouched.
    static func limited(_ sample: Float) -> Float {
        let size = abs(sample)
        guard size > knee else { return sample }
        let bent = knee + (1 - knee) * Float(tanh(Double((size - knee) / (1 - knee))))
        return sample < 0 ? -bent : bent
    }
}
