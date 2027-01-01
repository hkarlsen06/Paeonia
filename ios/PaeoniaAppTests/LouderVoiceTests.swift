import AVFoundation
import Foundation
import Testing
@testable import PaeoniaApp

struct LouderVoiceTests {
    @Test(arguments: [-21.5, -19, -8])
    func aMessageThatIsLoudEnoughPlaysAsItWasSent(speech: Float) {
        #expect(VoiceBoost.decibels(speech: speech, noise: -70) == 0)
    }

    @Test func aQuietMessageGetsToTheTargetButNeverMoreThanTwelveDecibels() {
        #expect(VoiceBoost.decibels(speech: -27, noise: -70) == 8)
        #expect(VoiceBoost.decibels(speech: -45, noise: -70) == 12)
        #expect(VoiceBoost.decibels(speech: -27, noise: -.infinity) == 8)
    }

    @Test func aNoisyRoomLimitsTheBoost() {
        #expect(VoiceBoost.decibels(speech: -33, noise: -50) == 8)
        #expect(VoiceBoost.decibels(speech: -28, noise: -43) == 0)
    }

    @Test func noiseAndAnAlmostSilentRecordingStayAsTheyAre() {
        #expect(VoiceBoost.decibels(speech: -45, noise: -58) == 0)
        #expect(VoiceBoost.decibels(speech: -52, noise: -90) == 0)
        #expect(VoiceBoost.decibels(speech: -.infinity, noise: -.infinity) == 0)
    }

    /// A tap on the phone in a quiet message. 20 dB is ten times the amplitude.
    @Test func aTapStaysUnderTheCeilingAndTheVoiceAroundItIsRaised() throws {
        var peaks = [Float](repeating: 0.05, count: 40)
        peaks[20] = 0.9
        peaks[39] = 0.5
        let gains = VoiceBoost.gains(peaks: peaks, decibels: 20)
        try #require(gains.count == 40)
        #expect(abs(gains[0] - 10) < 0.001)
        #expect(abs(gains[30] - 10) < 0.001)
        for frame in peaks.indices {
            // The volume glides to the next frame's gain, so both must hold.
            let highest = peaks[frame] * max(gains[frame], gains[min(frame + 1, 39)])
            #expect(highest <= 0.795, "frame \(frame)")
        }
        for (gain, next) in zip(gains, gains.dropFirst()) { #expect(abs(gain - next) < 2) }
    }

    /// The microphone can start with complete silence. It must not make a noisy room count as a quiet one.
    @Test func silenceAtTheStartDoesNotHideTheNoise() {
        var random: UInt32 = 1
        let samples = (0..<44_100).map { index -> Int16 in
            random = random &* 1_664_525 &+ 1_013_904_223
            return index < 4_410 ? 0 : Int16(random >> 16 % 401) - 200
        }
        let sound = LouderVoice.measured(samples)
        #expect(sound.speech > -50)
        #expect(VoiceBoost.decibels(speech: sound.speech, noise: sound.noise) == 0)
    }

    /// Two seconds of short tones with a peak of `peak` in an almost silent room, as a voice message is stored.
    private func message(peak: Float = 0.02) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "quiet-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC_HE, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
            ])
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 88_200))
            buffer.frameLength = 88_200
            let samples = try #require(buffer.floatChannelData)[0]
            for index in 0..<88_200 {
                let isOn = index % 22_050 < 15_000
                let room: Float = index.isMultiple(of: 2) ? 0.0003 : 0
                samples[index] = isOn ? peak * sin(Float(index) * 2 * .pi * 440 / 44_100) : room
            }
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    @Test func aQuietMessageBecomesLouderSoundOfTheSameLength() async throws {
        let raised = try #require(await LouderVoice.raised(message(), before: .now + .seconds(30)))
        #expect(abs(try AVAudioPlayer(data: raised).duration - 2) < 0.1)
        let peak = raised.dropFirst(44).withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() }
        // 12 dB is 3.98 times, so 0.0796 of 32,768.
        #expect(abs(try #require(peak) - 2_609) < 260)
    }

    @Test func onlyAQuietMessagePlaysFromLouderSound() async throws {
        let (quiet, loud) = (try message(), try message(peak: 0.5))
        let raised = try #require(await DailyVoicePlayer.preparePlayerOffMain(data: quiet)?.data)
        #expect(raised.starts(with: "RIFF".utf8))
        #expect(await DailyVoicePlayer.preparePlayerOffMain(data: loud)?.data == loud)
    }

    @Test func aMessageThatCannotBeReadInTimePlaysAsItWasSent() async throws {
        #expect(await LouderVoice.raised(Data("not sound".utf8), before: .now + .seconds(30)) == nil)
        #expect(await LouderVoice.raised(Data(), before: .now + .seconds(30)) == nil)
        #expect(await LouderVoice.raised(try message(), before: .now) == nil)
    }
}
