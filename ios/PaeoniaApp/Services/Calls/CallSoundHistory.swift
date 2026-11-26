import AVFoundation
import os
@preconcurrency import LiveKitWebRTC

/// The last few seconds of the call's sound, so a photo of the call has sound like a Live Photo
/// (`CallMotion`). It keeps both voices as they reach WebRTC: the partner's as this phone plays
/// it, and this person's as it is sent, so a muted microphone is silent here too.
///
/// Each side is one run of samples whose last sample is the time its newest piece arrived. A gap,
/// such as while the engine restarts, becomes silence. The partner's sound arrives as the remote
/// audio track's renderer.
nonisolated final class CallSoundHistory: NSObject, LKRTCAudioRenderer, @unchecked Sendable {
    static let shared = CallSoundHistory()

    static let sampleRate = 48_000.0
    static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
    static let span = CallFrameHistory.span
    /// Pieces arrive every 10 to 100 ms, so a later one means the sound stopped for a while.
    private static let longestGap: TimeInterval = 0.5

    enum Side {
        case partner, own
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

        /// This piece and `later`, which starts where this one ends.
        func followed(by later: Piece?) -> Piece {
            guard let later else { return self }
            return Piece(start: start, samples: samples + later.samples)
        }
    }

    private struct Run {
        var samples: [Float] = []
        var end: TimeInterval = 0
        var converter: AVAudioConverter?
    }

    private let runs = OSAllocatedUnfairLock(initialState: [Side: Run]())

    func render(pcmBuffer: AVAudioPCMBuffer) {
        add(pcmBuffer, from: .partner)
    }

    /// `time` is when the piece ends. A silenced piece keeps its length as silence.
    func add(
        _ buffer: AVAudioPCMBuffer,
        from side: Side,
        isSilenced: Bool = false,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        runs.withLockUnchecked { runs in
            var run = runs[side] ?? Run()
            guard var samples = Self.converted(buffer, with: &run.converter), !samples.isEmpty else { return }
            if isSilenced { samples = [Float](repeating: 0, count: samples.count) }
            let start = time - Double(samples.count) / Self.sampleRate
            if !run.samples.isEmpty, start - run.end > Self.longestGap {
                let silence = min(Int((start - run.end) * Self.sampleRate), Self.capacity)
                run.samples.append(contentsOf: repeatElement(0, count: silence))
            }
            run.samples.append(contentsOf: samples)
            // A second at a time, so the audio threads seldom move the samples.
            if run.samples.count > Self.capacity + Int(Self.sampleRate) {
                run.samples.removeFirst(run.samples.count - Self.capacity)
            }
            run.end = time
            runs[side] = run
        }
    }

    /// Both sides mixed, from `start` up to `end`, with silence where a side has none. Nil when
    /// neither side was heard in that time.
    func piece(from start: TimeInterval, to end: TimeInterval) -> Piece? {
        let count = Int(((end - start) * Self.sampleRate).rounded())
        guard count > 0 else { return nil }
        return runs.withLock { runs in
            var mixed = [Float](repeating: 0, count: count)
            var hasSound = false
            for run in runs.values where !run.samples.isEmpty {
                let first = Int(((start - run.end) * Self.sampleRate).rounded()) + run.samples.count
                let (lower, upper) = (max(0, -first), min(count, run.samples.count - first))
                guard lower < upper else { continue }
                for index in lower..<upper {
                    mixed[index] += run.samples[first + index]
                }
                hasSound = true
            }
            guard hasSound else { return nil }
            return Piece(start: start, samples: mixed.map { min(max($0, -1), 1) })
        }
    }

    /// Forgets the sound, such as when a call ends.
    func clear() {
        runs.withLock { $0 = [:] }
    }

    private static let capacity = Int(span * sampleRate)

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
