// Renders single notes from macOS's GS SoundFont to mono WAV files, for `wave-sound.py` and
// `arrival-sound.py`.
//
//     swift ios/Scripts/wave-sound-stems.swift NOTES.json OUTPUT_DIRECTORY
//
// NOTES.json is a list of {"name", "program", "pitch", "velocity", "seconds"}.

import AVFoundation
import Foundation

private struct Note: Decodable {
    let name: String
    let program: UInt8
    let pitch: UInt8
    let velocity: UInt8
    let seconds: Double
}

private let sampleRate = 44_100.0
private let soundBank = URL(
    fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"
)

private func render(_ note: Note, to directory: URL) throws {
    let engine = AVAudioEngine()
    let sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    let frames = Int(note.seconds * sampleRate)
    guard let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
          let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
          let block = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 512),
          let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
          let output = mono.floatChannelData
    else { throw NSError(domain: "wave-sound-stems", code: 1) }
    try engine.connectNode(sampler, to: engine.mainMixerNode, format: stereo)
    try sampler.loadSoundBankInstrument(
        at: soundBank, program: note.program,
        bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0
    )
    // No built-in reverb or chorus, so the script's own room is the only one.
    sampler.sendController(91, withValue: 0, onChannel: 0)
    sampler.sendController(93, withValue: 0, onChannel: 0)
    try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 512)
    try engine.start()
    defer { engine.stop() }
    sampler.startNote(note.pitch, withVelocity: note.velocity, onChannel: 0)

    while Int(mono.frameLength) < frames {
        let count = AVAudioFrameCount(min(512, frames - Int(mono.frameLength)))
        guard try engine.renderOffline(count, to: block) == .success, let channels = block.floatChannelData else {
            throw NSError(domain: "wave-sound-stems", code: 2)
        }
        for frame in 0..<Int(count) {
            output[0][Int(mono.frameLength) + frame] = 0.5 * (channels[0][frame] + channels[1][frame])
        }
        mono.frameLength += count
    }
    let file = try AVAudioFile(
        forWriting: directory.appendingPathComponent("\(note.name).wav"),
        settings: mono.format.settings
    )
    try file.write(from: mono)
}

private let arguments = CommandLine.arguments
private let notes = try JSONDecoder().decode([Note].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
for note in notes {
    try render(note, to: URL(fileURLWithPath: arguments[2]))
}
