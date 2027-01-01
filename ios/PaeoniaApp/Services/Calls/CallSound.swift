import AVFoundation
import OSLog
@preconcurrency import LiveKitWebRTC

/// The call's own sounds, `CallSound<rawValue>.caf` in Resources/CallSounds.
/// `ios/Scripts/app-sounds.py` makes them.
nonisolated enum CallSound: String, CaseIterable, Sendable {
    /// Loops on the caller's phone while the partner's phone rings.
    case ringback = "Ringback"
    /// Plays once on both phones when the call first connects.
    case connected = "Connected"
    /// Plays once on both phones when a call they talked on ends. The engine has stopped by then,
    /// so it plays outside it, and the system ends the call once it has played.
    case ended = "Ended"
    /// The partner's phone rings with it. The system call UI loops it as the ringtone, also while
    /// Paeonia is open, and `CallRinger` plays it for developer scenarios, so `CallSoundPlayer`
    /// leaves it out.
    case ring = "Ring"

    var fileName: String {
        "CallSound\(rawValue).caf"
    }

    var url: URL? {
        Bundle.main.url(forResource: fileName, withExtension: nil)
    }
}

/// Plays the call's sounds. Once WebRTC's audio engine runs, they play inside it: the player is
/// connected to the engine's main mixer next to the partner's voice (`LKRTCAudioDeviceModuleDelegate`).
/// The delegate methods hand the engine to `GameSoundPlayer` too, so game sounds play in it, and
/// to `CallScreenAudio`, which mixes a shared screen's sound into what the microphone sends.
/// Before that, as for the ringback, and after it, as for the ended sound, they play with
/// `AVAudioPlayer` in the call's audio session.
/// Nothing plays in a call before the system activates its audio.
///
/// `play`, `setRingback` and `stopAll` run on `CallAudio.queue`, after the engine changes asked for
/// before them, because starting or stopping a player waits on the system's audio service. The
/// engine calls the delegate methods on its own thread, and the lock keeps the two in order.
nonisolated final class CallSoundPlayer: NSObject, LKRTCAudioDeviceModuleDelegate, @unchecked Sendable {
    private let lock = NSLock()
    // Only touched under `lock`. Loaded lazily on first call use so cold app launch does not
    // decode `.caf` buffers or initialize `AVAudioPlayer`s on the main thread.
    private var hasLoadedAudio = false
    private var buffers: [CallSound: AVAudioPCMBuffer] = [:]
    private var durations: [CallSound: Duration] = [:]
    private var engineNode: AVAudioPlayerNode?
    private var players: [CallSound: AVAudioPlayer] = [:]
    private weak var engine: AVAudioEngine?
    private var gain = speakerGain

    private static let speakerGain: Float = 0.8
    /// The sounds are made for the speaker. At the speaker's gain the earpiece played the ringback
    /// as loud at the ear as the speaker did.
    private static let earpieceGain: Float = 0.1

    /// Outside the engine the ringback is the call's first sound, and playing it is what starts the
    /// phone's speaker and microphone, about 150 ms of work on an iPhone. The first chime came in the
    /// middle of that and crackled (2027-01-01). The ringback now starts this far before the end of
    /// its loop, which is silent after 1.9 of its 2.5 seconds, so the chime comes once they run.
    private static let ringbackLeadIn: TimeInterval = 0.4

    private func ensureLoadedLocked() {
        guard !hasLoadedAudio else { return }
        hasLoadedAudio = true
        var loadedBuffers: [CallSound: AVAudioPCMBuffer] = [:]
        for sound in CallSound.allCases where sound != .ring {
            guard let url = sound.url else { continue }
            loadedBuffers[sound] = GameSoundPlayer.load(url)
        }
        let loadedPlayers = Self.makePlayers()
        buffers = loadedBuffers
        players = loadedPlayers
        durations = loadedPlayers.mapValues { .seconds($0.duration) }
        if engineNode == nil { engineNode = AVAudioPlayerNode() }
        applyGain()
    }

    private static func makePlayers() -> [CallSound: AVAudioPlayer] {
        var players: [CallSound: AVAudioPlayer] = [:]
        for sound in CallSound.allCases where sound != .ring {
            guard let url = sound.url, let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.numberOfLoops = sound == .ringback ? -1 : 0
            players[sound] = player
        }
        return players
    }

    /// Replaces the players after the system's audio service restarted, which leaves the old
    /// ones dead. Runs on `CallAudio.queue` while the engine is released
    /// (`CallAudio.rebuildAfterServiceRestart`), so the next engine attaches the new node.
    func rebuild() {
        lock.withLock {
            guard hasLoadedAudio else { return }
            engineNode = AVAudioPlayerNode()
            players = Self.makePlayers()
            durations = players.mapValues { .seconds($0.duration) }
            applyGain()
        }
    }

    /// Plays the sounds softer while the call is on the earpiece, also a sound that is playing.
    func setOnEarpiece(_ isOnEarpiece: Bool) {
        CallAudio.queue.async {
            self.lock.withLock {
                let gain = isOnEarpiece ? Self.earpieceGain : Self.speakerGain
                guard gain != self.gain else { return }
                self.gain = gain
                self.applyGain()
                CallAudio.log.notice("sounds gain \(gain)")
            }
        }
    }

    private func applyGain() {
        engineNode?.volume = gain
        for player in players.values {
            player.volume = gain
        }
    }

    @discardableResult
    func play(_ sound: CallSound) -> Duration {
        let duration = lock.withLock { () -> Duration in
            if let existing = durations[sound] { return existing }
            guard let url = sound.url, let file = try? AVAudioFile(forReading: url),
                  file.processingFormat.sampleRate > 0 else { return .zero }
            let computed = Duration.seconds(Double(file.length) / file.processingFormat.sampleRate)
            durations[sound] = computed
            return computed
        }
        CallAudio.queue.async { self.lock.withLock { self.start(sound) } }
        return duration
    }

    func setRingback(_ isOn: Bool) {
        CallAudio.queue.async {
            self.lock.withLock {
                if isOn {
                    self.start(.ringback)
                } else {
                    self.stop(.ringback)
                }
            }
        }
    }

    func stopAll() {
        CallAudio.queue.async {
            self.lock.withLock {
                guard self.hasLoadedAudio else { return }
                for sound in CallSound.allCases {
                    self.stop(sound)
                }
            }
        }
    }

    private func start(_ sound: CallSound) {
        ensureLoadedLocked()
        if sound != .ended, startInEngine(sound) {
            CallAudio.log.notice("\(sound.rawValue, privacy: .public) playing in the engine")
        } else if let player = players[sound] {
            player.currentTime = sound == .ringback ? max(0, player.duration - Self.ringbackLeadIn) : 0
            let isPlaying = player.play()
            CallAudio.log.notice("\(sound.rawValue, privacy: .public) playing outside the engine: \(isPlaying)")
        }
    }

    private func startInEngine(_ sound: CallSound) -> Bool {
        guard let engine, engine.isRunning, let engineNode, engineNode.engine === engine,
              let buffer = buffers[sound] else {
            return false
        }
        engineNode.stop()
        engineNode.scheduleBuffer(buffer, at: nil, options: sound == .ringback ? .loops : [])
        do {
            try engineNode.playAudio()
            return true
        } catch {
            CallAudio.log.error("engine player did not start: \(error.logDescription, privacy: .public)")
            return false
        }
    }

    private func stop(_ sound: CallSound) {
        engineNode?.stop()
        players[sound]?.stop()
    }

    // MARK: The engine

    func audioDeviceModule(_ audioDeviceModule: LKRTCAudioDeviceModule, didCreateEngine engine: AVAudioEngine) -> Int {
        lock.withLock {
            ensureLoadedLocked()
            if let engineNode { engine.attach(engineNode) }
            self.engine = engine
        }
        GameSoundPlayer.shared.joinCallEngine(engine)
        CallScreenAudio.shared.joinCallEngine(engine)
        CallAudio.log.notice("engine created")
        return 0
    }

    // swiftlint:disable:next function_parameter_count
    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        engine: AVAudioEngine,
        configureOutputFromSource source: AVAudioNode,
        toDestination destination: AVAudioNode?,
        format: AVAudioFormat,
        context: [AnyHashable: Any]
    ) -> Int {
        lock.withLock {
            if let engineNode, let format = buffers[.ringback]?.format, engineNode.engine === engine {
                do {
                    try engine.connectNode(engineNode, to: engine.mainMixerNode, format: format)
                } catch {
                    CallAudio.log.error("engine player not connected: \(error.logDescription, privacy: .public)")
                }
            }
        }
        GameSoundPlayer.shared.connectInCallEngine(engine)
        CallAudio.log.notice("engine output connected: \(format, privacy: .public)")
        return 0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        willStartEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        CallAudio.log.notice("engine starting: playout=\(isPlayoutEnabled) recording=\(isRecordingEnabled)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            CallAudio.logState("engine started")
        }
        return 0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        willEnableEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool,
        isVoiceProcessingEnabled: Bool
    ) -> Int {
        CallAudio.log.notice("""
            engine enabling: playout=\(isPlayoutEnabled) recording=\(isRecordingEnabled) \
            voiceProcessing=\(isVoiceProcessingEnabled)
            """)
        return 0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        didStopEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        CallAudio.log.notice("engine stopped")
        return 0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        didDisableEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        willReleaseEngine engine: AVAudioEngine
    ) -> Int {
        lock.withLock {
            if let engineNode {
                engineNode.stop()
                if engineNode.engine === engine {
                    engine.detach(engineNode)
                }
            }
            self.engine = nil
        }
        GameSoundPlayer.shared.leaveCallEngine(engine)
        CallScreenAudio.shared.leaveCallEngine(engine)
        CallAudio.log.notice("engine released")
        return 0
    }

    // swiftlint:disable:next function_parameter_count
    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        engine: AVAudioEngine,
        configureInputFromSource source: AVAudioNode?,
        toDestination destination: AVAudioNode,
        format: AVAudioFormat,
        context: [AnyHashable: Any]
    ) -> Int {
        CallScreenAudio.shared.connectInput(in: engine, from: source, to: destination, format: format)
        return 0
    }

    func audioDeviceModule(
        _ audioDeviceModule: LKRTCAudioDeviceModule,
        didReceiveSpeechActivityEvent speechActivityEvent: LKRTCSpeechActivityEvent
    ) {}

    func audioDeviceModuleDidUpdateDevices(_ audioDeviceModule: LKRTCAudioDeviceModule) {}
}
