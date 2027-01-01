import Accelerate
import AVFoundation

/// Makes a quiet voice message louder while it plays. The sound is decoded, measured and raised in memory on
/// the phone. The message itself stays as it was sent, and nothing is written to disk.
nonisolated enum LouderVoice {
    private static let sampleRate = 44_100
    /// 10 ms, what loudness and peaks are measured over.
    private static let frame = 441
    /// Recordings stop at 60 seconds. Anything much longer isn't one, and plays as it is.
    private static let longest = 75 * sampleRate

    /// The message as louder WAV. Nil plays the message as it is: it is loud enough, holds no clear voice, can't
    /// be read, or took longer than `deadline`.
    @concurrent
    static func raised(_ message: Data, before deadline: ContinuousClock.Instant) async -> Data? {
        guard var samples = decoded(message, before: deadline), !samples.isEmpty else { return nil }
        // Whole frames, so the last one is measured too.
        samples += Array(repeating: 0, count: (frame - samples.count % frame) % frame)
        let sound = measured(samples)
        let boost = VoiceBoost.decibels(speech: sound.speech, noise: sound.noise)
        guard boost > 0 else { return nil }
        raise(&samples, by: VoiceBoost.gains(peaks: sound.peaks, decibels: boost))
        return wav(samples)
    }

    // MARK: Decoding

    /// `AVAudioFile` only reads from disk, so Audio File Services reads the bytes where they are.
    private static func decoded(_ message: Data, before deadline: ContinuousClock.Instant) -> [Int16]? {
        message.withUnsafeBytes { bytes in
            withUnsafePointer(to: bytes) { source in
                var file: AudioFileID?
                var reader: ExtAudioFileRef?
                defer {
                    if let reader { ExtAudioFileDispose(reader) }
                    if let file { AudioFileClose(file) }
                }
                let context = UnsafeMutableRawPointer(mutating: source)
                guard AudioFileOpenWithCallbacks(context, { context, position, count, buffer, read in
                    let bytes = context.assumingMemoryBound(to: UnsafeRawBufferPointer.self).pointee
                    let start = min(max(0, Int(position)), bytes.count)
                    let part = UnsafeRawBufferPointer(rebasing: bytes[start..<min(start + Int(count), bytes.count)])
                    if let base = part.baseAddress { buffer.copyMemory(from: base, byteCount: part.count) }
                    read.pointee = UInt32(part.count)
                    return noErr
                }, nil, { context in
                    Int64(context.assumingMemoryBound(to: UnsafeRawBufferPointer.self).pointee.count)
                }, nil, kAudioFileM4AType, &file) == noErr,
                    let file, ExtAudioFileWrapAudioFileID(file, false, &reader) == noErr, let reader
                else { return nil }
                return decoded(reader, before: deadline)
            }
        }
    }

    private static func decoded(_ reader: ExtAudioFileRef, before deadline: ContinuousClock.Instant) -> [Int16]? {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        guard ExtAudioFileGetProperty(reader, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr,
            format.mChannelsPerFrame == 1
        else { return nil }
        format = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16,
            mReserved: 0
        )
        guard ExtAudioFileSetProperty(reader, kExtAudioFileProperty_ClientDataFormat, size, &format) == noErr
        else { return nil }

        var samples: [Int16] = []
        var chunk = [Int16](repeating: 0, count: sampleRate)
        while true {
            var count = UInt32(chunk.count)
            let status = chunk.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
                    )
                )
                return ExtAudioFileRead(reader, &count, &list)
            }
            guard status == noErr else { return nil }
            guard count > 0 else { return samples }
            samples.append(contentsOf: chunk[..<Int(count)])
            guard samples.count <= longest, ContinuousClock.now < deadline else { return nil }
        }
    }

    // MARK: Measuring

    struct Sound {
        /// How loud the voice is, in LUFS. Pauses don't count.
        var speech: Float = -.infinity
        /// How loud the quietest moments are, which is the room between the words.
        var noise: Float = -.infinity
        /// The highest sample of every frame, from 0 to 1.
        var peaks: [Float] = []
    }

    /// Loudness as ITU-R BS.1770 measures it, which leaves out every part more than 10 LU below the rest.
    static func measured(_ samples: [Int16]) -> Sound {
        var sound = Sound()
        var energies: [Float] = []
        guard var weighting = vDSP.Biquad(
            coefficients: kWeighting, channelCount: 1, sectionCount: 2, ofType: Float.self
        ) else { return sound }
        var plain = [Float](repeating: 0, count: frame)
        var weighted = plain
        for start in stride(from: 0, to: samples.count, by: frame) {
            vDSP.convertElements(of: samples[start..<start + frame], to: &plain)
            vDSP.multiply(1 / 32_768, plain, result: &plain)
            sound.peaks.append(vDSP.maximumMagnitude(plain))
            weighting.apply(input: plain, output: &weighted)
            energies.append(vDSP.meanSquare(weighted))
        }

        // Blocks of 400 ms, one every 100 ms.
        let blocks = stride(from: 0, to: energies.count - 39, by: 10)
            .map { vDSP.mean(energies[$0..<$0 + 40]) }
            .filter { loudness($0) > -70 }
        guard !blocks.isEmpty else { return sound }
        let gate = loudness(vDSP.mean(blocks)) - 10
        sound.speech = loudness(vDSP.mean(blocks.filter { loudness($0) > gate }))
        // Complete silence, as before the microphone has started, says nothing about the room.
        let heard = energies.filter { loudness($0) > -90 }.sorted()
        sound.noise = loudness(heard[heard.count / 20])
        return sound
    }

    private static func loudness(_ energy: Float) -> Float { -0.691 + 10 * log10(energy) }

    /// The ear's K-weighting at 44.1 kHz: a shelf that lifts the treble, then a filter that drops the rumble.
    private static let kWeighting: [Double] = {
        func section(
            _ hertz: Double, _ quality: Double, _ zeros: (_ warp: Double, _ scale: Double) -> [Double]
        ) -> [Double] {
            let warp = tan(.pi * hertz / Double(sampleRate))
            let scale = 1 + warp / quality + warp * warp
            return zeros(warp, scale) + [2 * (warp * warp - 1) / scale, (1 - warp / quality + warp * warp) / scale]
        }
        let high = pow(10, 3.999843853973347 / 20)
        let quality = 0.7071752369554196
        let shelf = section(1_681.974450955533, quality) { warp, scale in
            let (middle, square) = (pow(high, 0.4996667741545416) * warp / quality, warp * warp)
            return [(high + middle + square) / scale, 2 * (square - high) / scale, (high - middle + square) / scale]
        }
        return shelf + section(38.13547087602444, 0.5003270373238773) { _, _ in [1, -2, 1] }
    }()

    // MARK: Raising

    /// Glides from one frame's gain to the next, so the volume never jumps.
    private static func raise(_ samples: inout [Int16], by gains: [Float]) {
        var plain = [Float](repeating: 0, count: frame)
        for (index, gain) in gains.enumerated() {
            let range = index * frame..<(index + 1) * frame
            let step = (gains[min(index + 1, gains.count - 1)] - gain) / Float(frame)
            vDSP.convertElements(of: samples[range], to: &plain)
            vDSP.multiply(plain, vDSP.ramp(withInitialValue: gain, increment: step, count: frame), result: &plain)
            vDSP.convertElements(of: plain, to: &samples[range], rounding: .towardNearestInteger)
        }
    }

    private static func wav(_ samples: [Int16]) -> Data {
        let size = samples.count * 2
        var data = Data(capacity: 44 + size)
        func add(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        add(UInt32(36 + size))
        data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16))
        // Whole numbers, one channel.
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(sampleRate))
        add(UInt32(sampleRate * 2))
        add(UInt16(2))
        add(UInt16(16))
        data.append(contentsOf: "data".utf8)
        add(UInt32(size))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
