#!/usr/bin/env swift
// Deterministic generator for Paeonia's melodic and crafted acoustic cues (25 GameSound CAFs + 4 CallSound CAFs).
// Uses macOS's sampled GS SoundFont (`gs_instruments.dls`) through the warm felt-piano filter and
// room-reflection treatment from `PairingGather` / `PairingRelease`, then normalizes with
// `ios/Scripts/normalize-game-sounds.py`.
//
// Usage:
//   swift ios/Scripts/melodic-sounds.swift
//   swift ios/Scripts/melodic-sounds.swift --library game
//   swift ios/Scripts/melodic-sounds.swift --library call
//   swift ios/Scripts/melodic-sounds.swift --output /tmp/melodic-check

import AVFoundation
import Foundation

private let sampleRate = 44_100.0
private let soundBankURL = URL(
    fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"
)

private enum Library: String, CaseIterable {
    case game, call
    var folderName: String { self == .game ? "GameSounds" : "CallSounds" }
    var prefix: String { self == .game ? "GameSound" : "CallSound" }
    var channels: Int { self == .game ? 1 : 2 }
}

private struct CueNote {
    let pitch: UInt8
    let velocity: UInt8
    let start: Double
    let attack: Double
    let decay: Double?
    let program: UInt8
}

private struct Cue {
    let library: Library
    let name: String
    let duration: Double
    let cutoff: Double
    let room: Double
    let fadeStart: Double
    let fadeEnd: Double
    let notes: [CueNote]

    init(
        _ library: Library, _ name: String, duration: Double, cutoff: Double,
        room: Double, fadeOut: Double, fadeEnd: Double? = nil, notes: [CueNote]
    ) {
        let end = fadeEnd ?? duration
        self.library = library; self.name = name; self.duration = duration
        self.cutoff = cutoff; self.room = room
        self.fadeStart = max(0, end - fadeOut); self.fadeEnd = end; self.notes = notes
    }

    var fileName: String { "\(library.prefix)\(name).caf" }
}

private struct StagedLibrary { let library: Library; let directory: URL; let fileNames: [String] }
private struct RenderError: LocalizedError {
    let errorDescription: String?
    init(_ msg: String) { errorDescription = msg }
}

private func writeLine(_ text: String, to handle: FileHandle = .standardOutput) {
    handle.write(Data((text + "\n").utf8))
}

private func note(
    _ pitch: UInt8, _ velocity: UInt8, _ start: Double = 0,
    attack: Double = 0.005, decay: Double? = nil, program: UInt8 = 0
) -> CueNote {
    CueNote(pitch: pitch, velocity: velocity, start: start, attack: attack, decay: decay, program: program)
}

// MARK: - Synthesis & felt-room shaping

private func renderNote(pitch: UInt8, velocity: UInt8, program: UInt8, seconds: Double) throws -> [[Double]] {
    let engine = AVAudioEngine()
    let sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)
    else { throw RenderError("Cannot allocate audio buffer") }
    try engine.connectNode(sampler, to: engine.mainMixerNode, format: format)
    try sampler.loadSoundBankInstrument(
        at: soundBankURL, program: program,
        bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0
    )
    // Disable built-in reverb and chorus so our room shaping stays deterministic.
    sampler.sendController(91, withValue: 0, onChannel: 0)
    sampler.sendController(93, withValue: 0, onChannel: 0)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
    try engine.start()
    defer { engine.stop() }
    sampler.startNote(pitch, withVelocity: velocity, onChannel: 0)

    let totalFrames = Int((seconds * sampleRate).rounded())
    var samples: [[Double]] = [[], []]
    samples[0].reserveCapacity(totalFrames); samples[1].reserveCapacity(totalFrames)
    while samples[0].count < totalFrames {
        let count = AVAudioFrameCount(min(512, totalFrames - samples[0].count))
        guard try engine.renderOffline(count, to: buffer) == .success,
              let channels = buffer.floatChannelData, buffer.frameLength == count
        else { throw RenderError("Offline instrument rendering failed") }
        for channel in 0..<2 {
            for frame in 0..<Int(count) { samples[channel].append(Double(channels[channel][frame])) }
        }
    }
    return samples
}

// Warm two-pole felt low-pass filter plus subtle cross-channel room reflections.
private func soften(_ samples: [[Double]], cutoff: Double, room: Double) -> [[Double]] {
    var result = samples
    let coefficient = 1 - exp(-2 * .pi * cutoff / sampleRate)
    for channel in 0..<2 {
        var first = 0.0, second = 0.0
        for frame in samples[channel].indices {
            first += coefficient * (samples[channel][frame] - first)
            second += coefficient * (first - second)
            result[channel][frame] = second
        }
    }
    let dry = result
    let taps: [(Double, Double)] = [(0.019, 0.36), (0.043, 0.25), (0.079, 0.15), (0.127, 0.08)]
    for channel in 0..<2 {
        for (seconds, tapGain) in taps {
            let delay = Int(((seconds + (channel == 0 ? 0.0 : 0.005)) * sampleRate).rounded())
            guard delay < samples[channel].count else { continue }
            for frame in delay..<samples[channel].count {
                result[channel][frame] += dry[1 - channel][frame - delay] * tapGain * room
            }
        }
    }
    return result
}

private func renderCue(_ cue: Cue) throws -> [[Double]] {
    let totalFrames = Int((cue.duration * sampleRate).rounded())
    var mix = [Array(repeating: 0.0, count: totalFrames), Array(repeating: 0.0, count: totalFrames)]
    for item in cue.notes {
        let startFrame = Int((item.start * sampleRate).rounded())
        guard startFrame < totalFrames else { continue }
        let remaining = Double(totalFrames - startFrame) / sampleRate
        let raw = try renderNote(pitch: item.pitch, velocity: item.velocity, program: item.program, seconds: remaining)
        for channel in 0..<2 {
            for offset in 0..<min(raw[channel].count, totalFrames - startFrame) {
                let age = Double(offset) / sampleRate
                let attack = 1 - exp(-age / max(item.attack, 0.0005))
                let decay = item.decay.map { exp(-age / $0) } ?? 1
                mix[channel][startFrame + offset] += raw[channel][offset] * attack * decay
            }
        }
    }
    var shaped = soften(mix, cutoff: cue.cutoff, room: cue.room)
    for channel in 0..<2 {
        for frame in 0..<totalFrames {
            let time = Double(frame) / sampleRate
            let fadeIn = min(time / 0.001, 1)
            let fadeOut: Double = if time >= cue.fadeEnd { 0 } else if time > cue.fadeStart {
                0.5 * (1 + cos(.pi * (time - cue.fadeStart) / max(cue.fadeEnd - cue.fadeStart, 0.001)))
            } else { 1 }
            shaped[channel][frame] *= fadeIn * fadeOut
        }
    }
    return shaped
}

private func writeCAF(_ stereo: [[Double]], cue: Cue, to url: URL) throws {
    let totalFrames = stereo[0].count
    let channels = cue.library.channels
    let output: [[Double]] = channels == 1 ? [(0..<totalFrames).map { 0.5 * (stereo[0][$0] + stereo[1][$0]) }] : stereo
    let peak = output.flatMap { $0 }.reduce(0.0) { max($0, abs($1)) }
    let scale = 0.70 / max(peak, 0.0001)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
    ]
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
          let channelData = buffer.floatChannelData
    else { throw RenderError("Cannot allocate output buffer for \(cue.fileName)") }
    buffer.frameLength = AVAudioFrameCount(totalFrames)
    for channel in 0..<channels {
        for frame in 0..<totalFrames {
            let sample = output[channel][frame] * scale
            guard sample.isFinite else { throw RenderError("Non-finite sample in \(cue.fileName)") }
            channelData[channel][frame] = Float(min(max(sample, -1), 1))
        }
    }
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
}

// MARK: - Musical & wooden board-game score (all in F major, matching Pairing's warm felt-piano world)

private func climbCues() -> [Cue] {
    // Chromatic semitone rise (G4..E5): builds tension to the leading tone E5, which Chime's F5 resolves.
    let scale: [UInt8] = [67, 68, 69, 70, 71, 72, 73, 74, 75, 76]
    return scale.enumerated().map { index, pitch in
        var notes = [
            note(pitch, UInt8(56 + index * 3), 0, attack: 0.0015, decay: 0.14, program: 12), // Marimba pop
            note(pitch, UInt8(48 + index * 3), 0, attack: 0.002, decay: 0.18, program: 0),   // Piano body
        ]
        if index >= 2 {
            notes.append(note(pitch + 12, UInt8(26 + (index - 2) * 6), 0.006, attack: 0.003, decay: 0.19, program: 8))
        }
        return Cue(
            .game, "Climb\(index + 1)", duration: 0.36,
            cutoff: 2_400 + Double(index) * 440, room: 0.26 + Double(index) * 0.025, fadeOut: 0.10, notes: notes
        )
    }
}

private struct DropSpec { let name: String; let body: UInt8; let knock: UInt8; let cutoff: Double }

private func boardWoodCues() -> [Cue] {
    // Wooden disc clacking onto the bottom rail of a slotted wooden frame (3 subtle variants).
    // ConnectFourFallingDiscView triggers the recoil hop dynamically at intensity 0.3 on a second variant.
    let drops = [
        DropSpec(name: "ConnectFourDrop1", body: 53, knock: 62, cutoff: 2_100),
        DropSpec(name: "ConnectFourDrop2", body: 52, knock: 60, cutoff: 1_950),
        DropSpec(name: "ConnectFourDrop3", body: 55, knock: 64, cutoff: 2_250),
    ]
    let dropCues = drops.map { spec in
        Cue(.game, spec.name, duration: 0.135, cutoff: spec.cutoff, room: 0.16, fadeOut: 0.032, notes: [
            note(spec.body, 88, 0.000, attack: 0.0005, decay: 0.034, program: 12),      // Low hollow wood body
            note(spec.knock, 96, 0.000, attack: 0.0005, decay: 0.022, program: 115),    // Crisp hardwood clack
            note(spec.knock + 7, 52, 0.004, attack: 0.0008, decay: 0.015, program: 115), // Frame slot edge click
        ])
    }
    // Snug woody-melodic claim seal for Dots & Boxes boxes and Ultimate Tic-Tac-Toe mini-boards.
    let stampCues = [
        Cue(.game, "Stamp1", duration: 0.68, cutoff: 2_650, room: 0.44, fadeOut: 0.22, notes: [
            note(65, 66, 0.000, attack: 0.002, decay: 0.18, program: 12), // Woody Marimba F4 knock
            note(72, 48, 0.000, attack: 0.002, decay: 0.16, program: 12), // Marimba C5
            note(65, 42, 0.000, attack: 0.004, decay: 0.42, program: 0),  // Piano F4 warmth
            note(69, 44, 0.050, attack: 0.005, decay: 0.40, program: 0),  // Piano A4
            note(72, 46, 0.050, attack: 0.005, decay: 0.42, program: 0),  // Piano C5
            note(77, 50, 0.054, attack: 0.004, decay: 0.44, program: 0),  // Piano F5 claim
            note(77, 46, 0.052, attack: 0.002, decay: 0.18, program: 12), // Crisp Marimba F5 seal
        ]),
        Cue(.game, "Stamp2", duration: 0.68, cutoff: 2_650, room: 0.44, fadeOut: 0.22, notes: [
            note(65, 66, 0.000, attack: 0.002, decay: 0.18, program: 12),
            note(69, 48, 0.000, attack: 0.002, decay: 0.16, program: 12),
            note(65, 42, 0.000, attack: 0.004, decay: 0.42, program: 0),
            note(72, 44, 0.050, attack: 0.005, decay: 0.40, program: 0),
            note(74, 42, 0.050, attack: 0.005, decay: 0.42, program: 0),
            note(77, 50, 0.054, attack: 0.004, decay: 0.44, program: 0),
            note(77, 46, 0.052, attack: 0.002, decay: 0.18, program: 12),
        ]),
    ]
    return dropCues + stampCues
}

private func feedbackCues() -> [Cue] {
    [
        Cue(.game, "Chime1", duration: 1.45, cutoff: 2_750, room: 0.55, fadeOut: 0.40, notes: [
            note(65, 40, 0.000, attack: 0.006, decay: 0.72), note(72, 36, 0.012, attack: 0.006, decay: 0.68),
            note(77, 48, 0.000, attack: 0.004, decay: 0.72), note(81, 44, 0.070, attack: 0.007, decay: 0.62),
            note(79, 30, 0.150, attack: 0.009, decay: 0.55), note(84, 46, 0.150, attack: 0.007, decay: 0.68),
            note(89, 32, 0.155, attack: 0.008, decay: 0.65),
        ]),
        Cue(.game, "Soft1", duration: 1.55, cutoff: 2_000, room: 0.60, fadeOut: 0.45, notes: [
            note(62, 38, 0.000, attack: 0.012, decay: 0.52), note(65, 34, 0.014, attack: 0.012, decay: 0.52),
            note(69, 38, 0.028, attack: 0.014, decay: 0.52), note(76, 32, 0.042, attack: 0.015, decay: 0.42),
            note(60, 36, 0.220, attack: 0.014, decay: 0.78), note(67, 34, 0.235, attack: 0.014, decay: 0.75),
            note(69, 30, 0.250, attack: 0.014, decay: 0.75), note(74, 34, 0.265, attack: 0.016, decay: 0.72),
        ]),
        Cue(.game, "Wrong1", duration: 0.58, cutoff: 1_650, room: 0.25, fadeOut: 0.18, notes: [
            note(65, 44, 0.000, attack: 0.004, decay: 0.18),
            note(57, 30, 0.115, attack: 0.006, decay: 0.24), note(62, 40, 0.115, attack: 0.005, decay: 0.24),
        ]),
        Cue(.game, "Nudge1", duration: 1.30, cutoff: 2_450, room: 0.55, fadeOut: 0.38, notes: [
            note(72, 38, 0.000, attack: 0.008, decay: 0.52),
            note(65, 28, 0.130, attack: 0.010, decay: 0.62), note(79, 42, 0.130, attack: 0.008, decay: 0.62),
        ]),
        // Nudge1 with C5 and G5 a whole step up, over the same F4, so it is heard as a lift from
        // Nudge. Change the two together.
        Cue(.game, "Uplift1", duration: 1.30, cutoff: 2_450, room: 0.55, fadeOut: 0.38, notes: [
            note(74, 38, 0.000, attack: 0.008, decay: 0.52),
            note(65, 28, 0.130, attack: 0.010, decay: 0.62), note(81, 42, 0.130, attack: 0.008, decay: 0.62),
        ]),
        Cue(.game, "Leave1", duration: 1.30, cutoff: 2_200, room: 0.55, fadeOut: 0.40, notes: [
            note(79, 36, 0.000, attack: 0.010, decay: 0.52),
            note(65, 28, 0.150, attack: 0.012, decay: 0.66), note(72, 34, 0.150, attack: 0.012, decay: 0.66),
        ]),
    ]
}

private func rewardCues() -> [Cue] {
    [
        Cue(.game, "Win1", duration: 2.10, cutoff: 2_900, room: 0.65, fadeOut: 0.50, notes: [
            note(53, 52, 0.000, attack: 0.004, decay: 1.25), note(60, 46, 0.020, attack: 0.005, decay: 1.15),
            note(69, 44, 0.040, attack: 0.005, decay: 1.10), note(76, 34, 0.060, attack: 0.007, decay: 0.95),
            note(79, 38, 0.080, attack: 0.007, decay: 0.95), note(81, 42, 0.165, attack: 0.008, decay: 0.65),
            note(84, 40, 0.275, attack: 0.008, decay: 0.65), note(86, 38, 0.390, attack: 0.008, decay: 0.65),
            note(72, 34, 0.520, attack: 0.010, decay: 0.95), note(89, 44, 0.520, attack: 0.008, decay: 0.95),
        ]),
        Cue(.game, "Bonus1", duration: 1.15, cutoff: 3_000, room: 0.50, fadeOut: 0.35, notes: [
            note(72, 36, 0.000, attack: 0.005, decay: 0.45), note(77, 40, 0.055, attack: 0.005, decay: 0.48),
            note(74, 28, 0.115, attack: 0.008, decay: 0.48), note(81, 46, 0.115, attack: 0.005, decay: 0.52),
            note(84, 42, 0.185, attack: 0.006, decay: 0.58),
        ]),
        Cue(.game, "LudoHome1", duration: 1.75, cutoff: 2_850, room: 0.60, fadeOut: 0.45, notes: [
            note(65, 40, 0.000, attack: 0.004, decay: 0.55), note(69, 42, 0.075, attack: 0.004, decay: 0.55),
            note(72, 44, 0.150, attack: 0.004, decay: 0.60), note(53, 42, 0.230, attack: 0.005, decay: 0.95),
            note(77, 46, 0.230, attack: 0.005, decay: 0.90), note(79, 34, 0.248, attack: 0.007, decay: 0.85),
            note(81, 38, 0.266, attack: 0.007, decay: 0.85), note(84, 40, 0.365, attack: 0.008, decay: 0.82),
        ]),
        Cue(.game, "PiccanteSameOne1", duration: 1.65, cutoff: 3_000, room: 0.60, fadeOut: 0.42, notes: [
            note(69, 40, 0.000, attack: 0.004, decay: 0.42), note(72, 40, 0.000, attack: 0.004, decay: 0.42),
            note(72, 42, 0.105, attack: 0.004, decay: 0.48), note(77, 44, 0.105, attack: 0.004, decay: 0.48),
            note(65, 42, 0.215, attack: 0.005, decay: 0.82), note(69, 38, 0.228, attack: 0.005, decay: 0.80),
            note(76, 36, 0.242, attack: 0.006, decay: 0.78), note(79, 38, 0.256, attack: 0.006, decay: 0.78),
            note(84, 46, 0.270, attack: 0.006, decay: 0.82), note(86, 36, 0.360, attack: 0.007, decay: 0.65),
            note(89, 40, 0.435, attack: 0.007, decay: 0.72),
        ]),
    ]
}

private func callCues() -> [Cue] {
    [
        Cue(.call, "Ring", duration: 2.50, cutoff: 3_600, room: 0.55, fadeOut: 0.55, fadeEnd: 2.35, notes: [
            note(72, 34, 0.000, attack: 0.005, decay: 0.90), note(77, 58, 0.000, attack: 0.004, decay: 0.90),
            note(81, 56, 0.180, attack: 0.004, decay: 0.85), note(84, 60, 0.360, attack: 0.004, decay: 0.90),
            note(81, 38, 0.600, attack: 0.006, decay: 0.95), note(89, 54, 0.600, attack: 0.005, decay: 1.05),
        ]),
        Cue(.call, "Ringback", duration: 2.50, cutoff: 2_300, room: 0.50, fadeOut: 0.55, fadeEnd: 1.85, notes: [
            note(77, 46, 0.000, attack: 0.012, decay: 0.72),
            note(81, 28, 0.260, attack: 0.014, decay: 0.72), note(84, 42, 0.260, attack: 0.012, decay: 0.78),
        ]),
        Cue(.call, "Connected", duration: 1.35, cutoff: 3_500, room: 0.50, fadeOut: 0.38, notes: [
            note(65, 34, 0.000, attack: 0.004, decay: 0.65), note(77, 54, 0.000, attack: 0.003, decay: 0.65),
            note(81, 56, 0.085, attack: 0.003, decay: 0.65), note(84, 60, 0.175, attack: 0.003, decay: 0.72),
            note(89, 40, 0.190, attack: 0.005, decay: 0.72),
        ]),
        Cue(.call, "Ended", duration: 0.95, cutoff: 2_600, room: 0.45, fadeOut: 0.32, notes: [
            note(84, 50, 0.000, attack: 0.005, decay: 0.42), note(81, 46, 0.115, attack: 0.006, decay: 0.42),
            note(72, 32, 0.235, attack: 0.008, decay: 0.46), note(77, 44, 0.235, attack: 0.006, decay: 0.46),
        ]),
    ]
}

// MARK: - CLI & normalization

private struct Options { var libraries = Library.allCases; var outputDirectory: URL?; var shouldNormalize = true }

private func parseOptions() throws -> Options {
    var options = Options(), selected: [Library] = [], index = 1
    let args = CommandLine.arguments
    while index < args.count {
        switch args[index] {
        case "--library":
            index += 1
            guard index < args.count, let lib = Library(rawValue: args[index]) else {
                throw RenderError("--library expects 'game' or 'call'")
            }
            selected.append(lib)
        case "--output":
            index += 1
            guard index < args.count else { throw RenderError("--output expects a directory path") }
            options.outputDirectory = URL(fileURLWithPath: args[index], isDirectory: true)
        case "--no-normalize": options.shouldNormalize = false
        default: throw RenderError("Unknown argument: \(args[index])")
        }
        index += 1
    }
    if !selected.isEmpty { options.libraries = selected }
    return options
}

private func normalize(library: Library, in directory: URL, files: [String], normalizer: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.standardInput = FileHandle.nullDevice
    process.arguments = [
        "python3", normalizer.path, "--write", "--library", library.rawValue,
        "--directory", directory.path, "--only",
    ] + files
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RenderError("normalize-game-sounds.py failed for \(library)") }
}

private func run() throws {
    let options = try parseOptions()
    let scriptDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let resourcesDir = scriptDir.appendingPathComponent("../PaeoniaApp/Resources", isDirectory: true).standardized
    let normalizerURL = scriptDir.appendingPathComponent("normalize-game-sounds.py")
    let fileManager = FileManager.default
    let scratch = fileManager.temporaryDirectory.appendingPathComponent("melodic-sounds-\(UUID().uuidString)")
    try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: scratch) }

    var staged: [StagedLibrary] = []
    for library in options.libraries {
        let cues = library == .game ? (feedbackCues() + rewardCues() + climbCues() + boardWoodCues()) : callCues()
        let libraryScratch = scratch.appendingPathComponent(library.folderName, isDirectory: true)
        try fileManager.createDirectory(at: libraryScratch, withIntermediateDirectories: true)
        for cue in cues {
            try writeCAF(try renderCue(cue), cue: cue, to: libraryScratch.appendingPathComponent(cue.fileName))
            writeLine("rendered \(cue.fileName) (\(String(format: "%.2f", cue.duration))s)")
        }
        let fileNames = cues.map(\.fileName).sorted()
        if options.shouldNormalize {
            try normalize(library: library, in: libraryScratch, files: fileNames, normalizer: normalizerURL)
        }
        staged.append(StagedLibrary(library: library, directory: libraryScratch, fileNames: fileNames))
    }

    for entry in staged {
        let destination = (options.outputDirectory ?? resourcesDir)
            .appendingPathComponent(entry.library.folderName, isDirectory: true)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for fileName in entry.fileNames {
            let target = destination.appendingPathComponent(fileName)
            if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
            try fileManager.moveItem(at: entry.directory.appendingPathComponent(fileName), to: target)
        }
    }
}

do { try run() } catch { writeLine("error: \(error.localizedDescription)", to: .standardError); exit(1) }
