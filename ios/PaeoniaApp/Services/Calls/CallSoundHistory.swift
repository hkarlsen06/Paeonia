import AVFoundation
import os
@preconcurrency import LiveKitWebRTC

/// The last few seconds of the call's sound, so a photo of the call has sound like a Live Photo
/// (`CallMotion`). It keeps the call as both phones send it: the partner's sound as this phone
/// plays it, and this person's voice and shared screen as they are sent, so a muted microphone is
/// silent here too.
///
/// Each side is one run of samples whose last sample is the time its newest piece ends. A gap,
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

    private struct Run {
        var samples: [Float] = []
        var end: TimeInterval = 0
    }

    private let runs = OSAllocatedUnfairLock(initialState: [Side: Run]())
    /// Each side has one thread that adds to it, so its converter never waits on another side.
    private let converters = Dictionary(uniqueKeysWithValues: Side.allCases.map {
        ($0, OSAllocatedUnfairLock<AVAudioConverter?>(uncheckedState: nil))
    })

    func render(pcmBuffer: AVAudioPCMBuffer) {
        add(pcmBuffer, from: .partner)
    }

    /// `time` is when the piece ends. `level` is how loud the partner heard the sound at a time,
    /// such as 0 while muted.
    func add(
        _ buffer: AVAudioPCMBuffer,
        from side: Side,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
        level: ((TimeInterval) -> Float)? = nil
    ) {
        guard var samples = converters[side]?.withLockUnchecked({ Self.converted(buffer, with: &$0) }),
              !samples.isEmpty
        else { return }
        let start = time - Double(samples.count) / Self.sampleRate
        if let level {
            for index in samples.indices {
                samples[index] *= level(start + Double(index) / Self.sampleRate)
            }
        }
        let piece = samples
        runs.withLock { runs in
            var run = runs[side] ?? Run()
            if !run.samples.isEmpty, start - run.end > side.longestGap {
                let silence = min(Int(((start - run.end) * Self.sampleRate).rounded()), Self.capacity)
                run.samples.append(contentsOf: repeatElement(0, count: silence))
            }
            run.samples.append(contentsOf: piece)
            // A second at a time, so the audio threads seldom move the samples.
            if run.samples.count > Self.capacity + Int(Self.sampleRate) {
                run.samples.removeFirst(run.samples.count - Self.capacity)
            }
            run.end = time
            runs[side] = run
        }
    }

    /// All sides mixed, from `start` up to `end`, with silence where a side has none. Nil when
    /// no side was heard in that time.
    func piece(from start: TimeInterval, to end: TimeInterval) -> Piece? {
        let count = Int(((end - start) * Self.sampleRate).rounded())
        guard count > 0 else { return nil }
        // Only the copy runs under the lock, which the audio threads wait on.
        let parts = runs.withLock { runs in
            runs.values.compactMap { run -> (offset: Int, samples: [Float])? in
                let first = Int(((start - run.end) * Self.sampleRate).rounded()) + run.samples.count
                let (lower, upper) = (max(0, -first), min(count, run.samples.count - first))
                guard lower < upper else { return nil }
                return (lower, Array(run.samples[(first + lower)..<(first + upper)]))
            }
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
        runs.withLock { $0 = [:] }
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

    /// `buffer` as mono samples at `sampleRate`.
    private static func converted(_ buffer: AVAudioPCMBuffer, with converter: inout AVAudioConverter?) -> [Float]? {
        guard let format, buffer.frameLength > 0 else { return nil }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else { return nil }
        let frames = Double(buffer.frameLength) * sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(frames.rounded(.up))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var isConsumed = false
        let status = converter.convert(to: output, error: nil) { _, inputStatus in
            if isConsumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            isConsumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
