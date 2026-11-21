import AVFoundation
import Foundation

/// A moment on the way to the first sound of a call, which the stats show (`CallFirstSound`).
nonisolated enum CallSoundMoment: CaseIterable, Sendable {
    /// The microphone records.
    case recording
    /// The first audio packet left for the partner. Mute and silence still send packets, so this
    /// says nothing about sound.
    case sent
    /// The first audio packet arrived from the partner.
    case received
    /// The partner's voice reached the speaker: the jitter buffer gave out samples while the
    /// engine plays.
    case played
}

/// Which moments of the first sound the stats have shown so far.
nonisolated struct CallFirstSound: Sendable {
    private var heard: Set<CallSoundMoment> = []

    var hasPlayed: Bool {
        heard.contains(.played)
    }

    var isComplete: Bool {
        heard.count == CallSoundMoment.allCases.count
    }

    /// The moments `sample` shows for the first time.
    mutating func note(_ sample: CallStatsSample, engine: CallAudio.EngineState) -> [CallSoundMoment] {
        let new = CallSoundMoment.allCases.filter { moment in
            guard !heard.contains(moment) else { return false }
            return switch moment {
            case .recording: engine.isRecording
            case .sent: sample.audio.packetsSent > 0
            case .received: sample.audioReceived.packetsReceived > 0
            case .played: engine.isPlaying && sample.partnerAudio.samplesPlayed > 0
            }
        }
        heard.formUnion(new)
        return new
    }
}

/// The microphone mode the person picked in Control Center, and the one iOS uses now. Only the
/// person can change it.
nonisolated struct CallMicrophoneModes: Equatable, Sendable {
    var preferred: AVCaptureDevice.MicrophoneMode
    var active: AVCaptureDevice.MicrophoneMode

    static var current: Self {
        Self(preferred: AVCaptureDevice.preferredMicrophoneMode, active: AVCaptureDevice.activeMicrophoneMode)
    }
}

/// What the partner's voice went through over the whole call, from the counters of each
/// connection. A new connection's counters start at zero, so each is counted from its own start.
nonisolated struct CallReceivedAudioTally: Sendable {
    private(set) var interruptions = 0
    private(set) var interruptionSeconds = 0.0
    private(set) var samples = 0
    private(set) var samplesConcealed = 0
    /// The connection moved to another path after its first pick.
    private(set) var pathSwitches = 0
    private(set) var networkTypes: Set<String> = []
    private(set) var hasSamples = false
    private var counted: CallStatsSample?

    /// Nil before any sample showed a path.
    var reportedNetworkTypes: [CallQualityReport.NetworkType]? {
        guard !networkTypes.isEmpty else { return nil }
        return Set(networkTypes.map(CallQualityReport.NetworkType.init)).sorted { $0.rawValue < $1.rawValue }
    }

    var concealedPercent: Double? {
        samples > 0 ? Double(samplesConcealed) / Double(samples) * 100 : nil
    }

    mutating func add(_ sample: CallStatsSample) {
        hasSamples = true
        if let networkType = sample.networkType {
            networkTypes.insert(networkType)
        }
        // A counter that went down belongs to a connection that started again at the same address.
        let before = counted.flatMap { $0.connection == sample.connection ? $0 : nil }
        func growth<Value: Numeric & Comparable>(_ now: Value, _ earlier: Value?) -> Value {
            guard let earlier, now >= earlier else { return now }
            return now - earlier
        }
        let audio = sample.partnerAudio
        interruptions += growth(audio.interruptions, before?.partnerAudio.interruptions)
        interruptionSeconds += growth(audio.interruptionSeconds, before?.partnerAudio.interruptionSeconds)
        samples += growth(audio.samples, before?.partnerAudio.samples)
        samplesConcealed += growth(audio.samplesConcealed, before?.partnerAudio.samplesConcealed)
        // Each connection's first pick is no switch.
        let picksBefore = before.flatMap { $0.pathPicks <= sample.pathPicks ? $0.pathPicks : nil } ?? 0
        pathSwitches += max(sample.pathPicks - max(picksBefore, 1), 0)
        counted = sample
    }
}

/// The phone's heat, battery and Low Power Mode over the call, from `CallDevicePower`'s states.
nonisolated struct CallPowerTally: Sendable {
    private var startedAt: ContinuousClock.Instant?
    private var last: CallPowerState?
    private var lastAt: ContinuousClock.Instant?
    private(set) var secondsPerHeat: [CallQualityReport.Heat: Double] = [:]
    private(set) var untilSerious: Duration?
    private(set) var batteryAtStart: Float?
    private(set) var batteryAtEnd: Float?
    /// Nil while iOS does not know the battery, such as on the simulator.
    private(set) var unpluggedSeconds: Double?
    private(set) var hadLowPowerMode = false

    /// Each state the phone was in, from the call's start, and the last one again at the end.
    mutating func note(_ state: CallPowerState, at instant: ContinuousClock.Instant) {
        if let last, let lastAt {
            let seconds = max((instant - lastAt) / .seconds(1), 0)
            secondsPerHeat[CallQualityReport.Heat(last.thermalState), default: 0] += seconds
            if last.batteryLevel != nil {
                unpluggedSeconds = (unpluggedSeconds ?? 0) + (last.isPluggedIn ? 0 : seconds)
            }
        }
        let start = startedAt ?? instant
        startedAt = start
        if untilSerious == nil, state.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            untilSerious = instant - start
        }
        batteryAtStart = batteryAtStart ?? state.batteryLevel
        batteryAtEnd = state.batteryLevel ?? batteryAtEnd
        if state.batteryLevel != nil, unpluggedSeconds == nil {
            unpluggedSeconds = 0
        }
        hadLowPowerMode = hadLowPowerMode || state.isLowPowerMode
        last = state
        lastAt = instant
    }

    /// Counts the time since the last state up to `instant`.
    mutating func finish(at instant: ContinuousClock.Instant) {
        if let last {
            note(last, at: instant)
        }
    }
}

extension AVCaptureDevice.MicrophoneMode {
    /// The name the quality report and the `CallAudio` log use.
    nonisolated var name: String {
        CallQualityReport.MicrophoneMode(self).rawValue
    }
}
