import AVFoundation
import OSLog
@preconcurrency import LiveKitWebRTC

/// The call's side of the audio session and WebRTC's audio engine. The session's category and
/// mode are set before the system reports the call, as Apple asks of call apps, and again at
/// activation when another app's call kept them from holding (`ensureCallCategory`). During the
/// call the app changes only the speaker option, when the person taps Speaker or holds a call on
/// the speaker to their ear. The mode is `.default`: in `voiceChat` iOS plays every sound that
/// skips voice processing far quieter, and the ringback was barely audible. The engine turns on voice
/// processing itself, whatever the mode, and iOS then switches the mode to `voiceChat` on its own.
/// The system activates the session, and the engine runs only inside that activation. Nothing
/// here calls `setActive`.
///
/// Every call starts on the speaker through `.defaultToSpeaker`, which leaves AirPods, a headset
/// or a car alone. An output override would not last, because iOS drops it when it switches the
/// mode.
enum CallAudio {
    /// The engine's availability, the call's sounds (`CallSoundPlayer`) and the state log change
    /// here, one after another. Each change waits for WebRTC's audio thread or the system's
    /// audio service, up to 160 ms on an iPhone, and on the main thread it stalled the call
    /// screen for about 320 ms as it slid up when a call started.
    nonisolated static let queue = DispatchQueue(label: "no.paeonia.app.call-audio", qos: .userInitiated)

    private nonisolated(unsafe) static var pendingSounds: CallSoundPlayer?
    private nonisolated(unsafe) static var isModuleConfigured = false

    /// Lazily initializes LiveKitWebRTC's audio device module on the first real call instead of on
    /// every cold app launch. Access only on `CallAudio.queue`.
    nonisolated private static var module: LKRTCAudioDeviceModule {
        let audioModule = CallMediaFactory.shared.audioDeviceModule
        if !isModuleConfigured {
            isModuleConfigured = true
            audioModule.observer = pendingSounds
            audioModule.duckingLevel = .min
            audioModule.setMuteMode(.inputMixer)
            _ = audioModule.setEngineAvailability(
                LKRTCAudioEngineAvailability(isInputAvailable: ObjCBool(false), isOutputAvailable: ObjCBool(false))
            )
        }
        return audioModule
    }

    /// Remembers the call sound observer without booting `LiveKitWebRTC` during cold launch. The
    /// audio engine is configured on `CallAudio.queue` the first time a call actually touches it.
    nonisolated static func configureAtLaunch(sounds: CallSoundPlayer) {
        queue.async {
            pendingSounds = sounds
            if isModuleConfigured {
                module.observer = sounds
            }
        }
    }

    nonisolated private static let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]

    /// The person's Speaker choice for the call, kept so the session can be set up again with it
    /// after the system's audio service restarts.
    private static var usesSpeaker = true
    /// The proximity sensor moved the sound from the speaker to the earpiece, and moves it back
    /// when the phone leaves the ear.
    private static var isOnEarpieceForEar = false

    /// Sets the call's category before the system reports the call.
    static func prepareCategory() {
        usesSpeaker = true
        isOnEarpieceForEar = false
        applyCallCategory(usesSpeaker: true)
        // Warm and configure the audio module off the main thread as the call begins.
        queue.async { _ = module }
    }

    /// Sets the call's category again when the system activates the call's audio, if it did not
    /// hold. iOS refuses it with `!pri` while another app's call owns the audio: a call started
    /// during FaceTime stayed `.ambient`, with no microphone and the partner unheard, until a
    /// Speaker tap set the category 90 seconds later (2026-12-06). Once activated, the call owns
    /// the session.
    static func ensureCallCategory() {
        let usesSpeaker = usesSpeaker && !isOnEarpieceForEar
        queue.async {
            guard AVAudioSession.sharedInstance().category != .playAndRecord else { return }
            log.notice("the call's category did not hold before activation, setting it again")
            applyCallCategory(usesSpeaker: usesSpeaker)
        }
    }

    /// iOS mutes haptics while the microphone records unless the session allows them, and
    /// `CallHaptics` plays during the call.
    nonisolated private static func applyCallCategory(usesSpeaker: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: usesSpeaker ? options.union(.defaultToSpeaker) : options
            )
        } catch {
            log.error("the call's category was refused: \(String(describing: error), privacy: .public)")
        }
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
    }

    /// The system's audio service restarted. That puts the session back at its defaults and
    /// leaves the engine and every player from before dead, in a call or not. This releases the
    /// engine, gives the session its category again, replaces the players, and makes the engine
    /// available again if the system had activated the call's audio. WebRTC's audio module
    /// creates a new `AVAudioEngine` each time it becomes available, and has no handling of its
    /// own for a restart. Nothing here activates the session, which stays the system's job.
    ///
    /// `onEngineBack` runs on the main thread once the module has its engine again. It never
    /// runs when the system had not activated the call's audio, or when the engine stays
    /// refused, such as while the session is no longer active.
    static func rebuildAfterServiceRestart(
        sounds: CallSoundPlayer,
        isInCall: Bool,
        onEngineBack: @escaping @MainActor @Sendable () -> Void
    ) {
        let usesSpeaker = usesSpeaker && !isOnEarpieceForEar
        queue.async {
            let wasAvailable = isEngineAvailable
            if wasAvailable {
                setEngineAvailable(false)
                self.onEngineBack = onEngineBack
            }
            if isInCall {
                applyCallCategory(usesSpeaker: usesSpeaker)
            } else {
                PaeoniaAudioSession.useAmbient()
            }
            sounds.rebuild()
            if wasAvailable {
                setEngineAvailable(true)
            }
        }
    }

    /// Prepares the microphone without starting the engine, so the engine starts once, with the
    /// partner's voice and the microphone together, when the phones connect. Started for the
    /// voice alone, it restarted for the microphone a moment later and cut off the connected
    /// chime.
    nonisolated static func didActivate(_: AVAudioSession) {
        queue.async {
            systemAudioIsActive = true
            noteSystemActivation(true)
            setEngineAvailable(true)
        }
    }

    /// The phones connected and need the microphone running. When recording failed to start while
    /// the session or route was still settling, a brief check starts it again.
    nonisolated static func noteMediaConnected() {
        queue.async {
            isRecordingWanted = true
            guard isEngineAvailable, hasMicrophonePermission else { return }
            if !module.engineAvailability.isInputAvailable.boolValue {
                setEngineAvailable(false)
                setEngineAvailable(true)
            } else if !module.isRecordingAlwaysPreparedMode {
                ensureRecording()
            } else if !module.isRecording {
                scheduleRecordingCheck(reason: "connected")
            }
        }
    }

    /// Tells WebRTC's own audio session object that the system activated or deactivated the
    /// call's audio. After an interruption ends, or the audio service restarts, that object sets
    /// the session active or inactive by its own count of activations. Left at zero, the count
    /// made it deactivate the call's session in the middle of a call. Runs on `queue`.
    nonisolated private static func noteSystemActivation(_ isActive: Bool) {
        guard isActive != hasSystemActivation else { return }
        hasSystemActivation = isActive
        let session = AVAudioSession.sharedInstance()
        if isActive {
            LKRTCAudioSession.sharedInstance().audioSessionDidActivate(session)
        } else {
            LKRTCAudioSession.sharedInstance().audioSessionDidDeactivate(session)
        }
    }

    /// Only touched on `queue`.
    nonisolated(unsafe) private static var hasSystemActivation = false

    /// The system deactivated the call's audio, such as during an interruption. Keeps
    /// `isRecordingWanted` so reactivation brings the microphone back.
    nonisolated static func didDeactivate(_: AVAudioSession) {
        queue.async {
            systemAudioIsActive = false
            deactivateEngine()
        }
    }

    /// The system activated a call's audio and has not deactivated it yet. Kept apart from
    /// `hasSystemActivation`, which `stopEngine()` clears when the call ends, before the
    /// system's deactivation arrives. Only touched on `queue`.
    nonisolated(unsafe) private static var systemAudioIsActive = false

    /// Stops the engine when the call ends, even if the system never deactivates its audio.
    nonisolated static func stopEngine() {
        queue.async {
            isRecordingWanted = false
            deactivateEngine()
        }
    }

    /// Runs on `queue`.
    nonisolated private static func deactivateEngine() {
        recoveryCheckGeneration += 1
        recordingGeneration += 1
        recoveries = 0
        onEngineBack = nil
        guard isModuleConfigured else {
            noteSystemActivation(false)
            return
        }
        module.setRecordingAlwaysPreparedMode(false)
        setEngineAvailable(false)
        noteSystemActivation(false)
    }

    /// Runs on `queue`. The module refuses to build its engine while the session is still
    /// changing, such as right after a new category, when the microphone reports no format yet.
    /// It leaves the engine unavailable then, and the call would stay silent, so this tries
    /// again for as long as the engine is still wanted.
    ///
    /// Input stays unavailable until microphone permission is granted, so WebRTC does not fail
    /// `StartRecording` against an unanswered permission prompt. Once availability succeeds with
    /// permission granted, recording is prepared (and started if the call has connected).
    nonisolated private static func setEngineAvailable(
        _ isOn: Bool,
        attempt: Int = 1,
        generation: Int? = nil
    ) {
        if generation == nil {
            engineGeneration += 1
            recordingGeneration += 1
        }
        let currentGeneration = generation ?? engineGeneration
        isEngineAvailable = isOn
        let inputAvailable = isOn && hasMicrophonePermission
        let result = module.setEngineAvailability(
            LKRTCAudioEngineAvailability(
                isInputAvailable: ObjCBool(inputAvailable),
                isOutputAvailable: ObjCBool(isOn)
            )
        )
        isEngineUp = isOn && result == 0
        guard isOn else { return }
        guard result != 0 else {
            Task { @MainActor in onEngineStart?() }
            if hasMicrophonePermission {
                ensureRecording()
            }
            if let engineBack = onEngineBack {
                onEngineBack = nil
                Task { @MainActor in engineBack() }
            }
            return
        }
        log.error("engine not available, error \(result), attempt \(attempt)")
        guard attempt < engineAttempts else { return }
        queue.asyncAfter(deadline: .now() + engineRetryDelay) {
            guard currentGeneration == engineGeneration, isEngineAvailable else { return }
            setEngineAvailable(true, attempt: attempt + 1, generation: currentGeneration)
        }
    }

    /// Runs on `queue`. Prepares the microphone (and starts recording if the call has connected
    /// and the module is not recording yet), retrying while the audio session settles after a
    /// permission grant, interruption or service restart.
    nonisolated private static func ensureRecording(attempt: Int = 1, generation: Int? = nil) {
        guard isEngineAvailable, hasMicrophonePermission else { return }
        if generation == nil {
            recordingGeneration += 1
        }
        let currentGeneration = generation ?? recordingGeneration
        if !module.isRecordingAlwaysPreparedMode {
            let prepared = module.setRecordingAlwaysPreparedMode(true)
            if prepared != 0 {
                log.error("recording prepare failed, error \(prepared), attempt \(attempt)")
                retryEnsureRecording(attempt: attempt, generation: currentGeneration)
                return
            }
        }
        if isRecordingWanted, !module.isRecording {
            let started = module.initAndStartRecording()
            if started != 0 {
                log.error("recording start failed, error \(started), attempt \(attempt)")
                retryEnsureRecording(attempt: attempt, generation: currentGeneration)
                return
            }
            log.notice("recording started on recovery, attempt \(attempt)")
        }
    }

    nonisolated private static func retryEnsureRecording(attempt: Int, generation: Int) {
        guard attempt < engineAttempts else { return }
        queue.asyncAfter(deadline: .now() + engineRetryDelay) {
            guard generation == recordingGeneration, isEngineAvailable, hasMicrophonePermission else { return }
            ensureRecording(attempt: attempt + 1, generation: generation)
        }
    }

    /// Checks after a short beat that WebRTC's own recovery resumed the engine and microphone.
    /// Does nothing when both are already running.
    nonisolated static func verifyRunning(after reason: String) {
        queue.async {
            scheduleRecordingCheck(reason: reason)
        }
    }

    /// WebRTC rebuilds its engine on its own after a route change, and stepping in while it
    /// does restarts the engine again, so this steps in only when the engine is up and the
    /// microphone is still off at two checks in a row. A new event starts the checks over.
    /// While `setEngineAvailable` still retries, its retries own the engine, and stepping in
    /// would cancel them.
    nonisolated private static func scheduleRecordingCheck(reason: String, check: Int = 1) {
        if check == 1 {
            recoveryCheckGeneration += 1
        }
        let generation = recoveryCheckGeneration
        queue.asyncAfter(deadline: .now() + recoveryCheckDelay) {
            guard generation == recoveryCheckGeneration,
                  isEngineUp,
                  isRecordingWanted,
                  hasMicrophonePermission
            else { return }
            guard !module.isEngineRunning || !module.isRecording else {
                recoveries = 0
                return
            }
            guard check >= recoveryChecks else {
                scheduleRecordingCheck(reason: reason, check: check + 1)
                return
            }
            guard recoveries < maxRecoveries else { return }
            recoveries += 1
            log.error("""
                audio not recording after \(reason, privacy: .public): \
                running=\(module.isEngineRunning) recording=\(module.isRecording), recovering \
                (\(recoveries) of \(maxRecoveries))
                """)
            if !module.isEngineRunning || !module.engineAvailability.isInputAvailable.boolValue {
                setEngineAvailable(false)
                setEngineAvailable(true)
            } else {
                ensureRecording()
            }
        }
    }

    /// Enough tries to last until the call gives up on its audio (`CallMachine.audioActivationTimeout`).
    nonisolated private static let engineAttempts = 15
    nonisolated private static let engineRetryDelay: TimeInterval = 0.3
    nonisolated private static let recoveryCheckDelay: TimeInterval = 0.5
    nonisolated private static let recoveryChecks = 2
    /// A recovery that fails restarts the engine, which changes the route and checks again.
    /// The cap keeps a microphone that cannot start from cutting the partner's voice every
    /// second. A check that finds the microphone recording resets it.
    nonisolated private static let maxRecoveries = 3
    /// Set by `rebuildAfterServiceRestart`, and dropped when the call's audio turns off. Only
    /// touched on `queue`.
    nonisolated(unsafe) private static var onEngineBack: (@MainActor @Sendable () -> Void)?

    /// Runs on the main thread each time the module takes a new audio engine: at the start of a
    /// call's audio, after an interruption, a restart of the audio service, or a recovery. Sleep
    /// mode starts its quiet time over then (`CallEngine.noteSleepDisturbed`).
    static var onEngineStart: (() -> Void)?

    /// Only touched on `queue`.
    nonisolated(unsafe) private static var isEngineAvailable = false
    /// The last time the engine was wanted, the module accepted it. False while
    /// `setEngineAvailable` retries.
    nonisolated(unsafe) private static var isEngineUp = false
    nonisolated(unsafe) private static var recoveries = 0
    nonisolated(unsafe) private static var isRecordingWanted = false
    nonisolated(unsafe) private static var engineGeneration = 0
    nonisolated(unsafe) private static var recordingGeneration = 0
    nonisolated(unsafe) private static var recoveryCheckGeneration = 0

    nonisolated private static var hasMicrophonePermission: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    nonisolated private static var microphonePermissionLabel: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: "granted"
        case .denied: "denied"
        default: "undetermined"
        }
    }

    nonisolated static let log = Logger(subsystem: "no.paeonia.app", category: "CallAudio")

    nonisolated struct EngineState: Sendable {
        var isPlaying: Bool
        var isRecording: Bool
    }

    /// Whether the engine plays and records now, read on `queue` like every other change to it.
    nonisolated static func engineState() async -> EngineState {
        await withCheckedContinuation { continuation in
            queue.async {
                let state = EngineState(isPlaying: module.isPlaying, isRecording: module.isRecording)
                continuation.resume(returning: state)
            }
        }
    }
}

// MARK: Diagnostics, routes and permissions

extension CallAudio {
    /// Whether the system still holds a call's audio, read on `queue` after every change that
    /// was already waiting there.
    nonisolated static func systemHoldsAudio() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: systemAudioIsActive) }
        }
    }

    /// Returns once everything already waiting on `queue` has run.
    nonisolated static func drain() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Logs the session's state at each audio step of a call. A device's console shows it when
    /// the app launches with `OS_ACTIVITY_DT_MODE=YES`.
    nonisolated static func logState(_ moment: String) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            let outputs = session.currentRoute.outputs
                .map { "\($0.portType.rawValue)/\($0.channels?.count ?? 0)ch" }
                .joined(separator: ",")
            let inputs = session.currentRoute.inputs
                .map { "\($0.portType.rawValue)/\($0.channels?.count ?? 0)ch" }
                .joined(separator: ",")
            let microphone = CallMicrophoneModes.current
            log.notice("""
                \(moment, privacy: .public): outputs=\(outputs, privacy: .public) \
                inputs=\(inputs, privacy: .public) mic=\(microphonePermissionLabel, privacy: .public) \
                category=\(session.category.rawValue, privacy: .public) \
                mode=\(session.mode.rawValue, privacy: .public) \
                options=\(session.categoryOptions.rawValue) volume=\(session.outputVolume) \
                engineRunning=\(module.isEngineRunning) playing=\(module.isPlaying) recording=\(module.isRecording) \
                alwaysPrepared=\(module.isRecordingAlwaysPreparedMode) otherAudio=\(session.isOtherAudioPlaying) \
                micMode=\(microphone.preferred.name, privacy: .public)/\(microphone.active.name, privacy: .public)
                """)
        }
    }

    static func currentRoute() -> CallAudioRoute {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return .receiver
        }
        switch output.portType {
        case .builtInReceiver:
            return .receiver
        case .builtInSpeaker:
            return .speaker
        default:
            return .external(name: output.portName)
        }
    }

    /// Sends the sound to the speaker, or to the earpiece unless something such as AirPods or a
    /// car is connected. The override also takes the sound from AirPods to the speaker.
    static func useSpeaker(_ isOn: Bool) {
        usesSpeaker = isOn
        isOnEarpieceForEar = false
        routeToSpeaker(isOn)
    }

    /// A call on the speaker moves to the earpiece while the phone is held to the ear, and back to
    /// the speaker when it leaves the ear. AirPods, a car, and a call the person put on the earpiece
    /// stay where they are.
    static func followProximity(isNearEar: Bool) {
        let route = currentRoute()
        if isNearEar, route == .speaker {
            isOnEarpieceForEar = true
            routeToSpeaker(false)
        } else if !isNearEar, isOnEarpieceForEar {
            isOnEarpieceForEar = false
            if route == .receiver {
                routeToSpeaker(true)
            }
        }
    }

    private static func routeToSpeaker(_ isOn: Bool) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(
                .playAndRecord,
                mode: session.mode,
                options: isOn ? options.union(.defaultToSpeaker) : options
            )
            try? session.overrideOutputAudioPort(isOn ? .speaker : .none)
        }
    }

    /// Asks for the microphone when the person has not answered yet.
    static func microphoneAllowed() async -> Bool {
        switch microphonePermission {
        case .granted:
            true
        case .denied:
            false
        default:
            await AVAudioApplication.requestRecordPermission()
        }
    }

    static var microphonePermission: AVAudioApplication.recordPermission {
        AVAudioApplication.shared.recordPermission
    }

    static var cameraPermission: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static var needsCameraPrompt: Bool {
        cameraPermission == .notDetermined
    }

    /// Starts the engine again once the microphone is allowed during a call, so it records.
    /// Before the system activates the call's audio there is nothing to restart.
    nonisolated static func restartForMicrophone() {
        queue.async {
            guard isEngineAvailable else { return }
            setEngineAvailable(false)
            setEngineAvailable(true)
            scheduleRecordingCheck(reason: "microphone granted")
        }
    }

    static func cameraAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            true
        case .notDetermined:
            await AVCaptureDevice.requestAccess(for: .video)
        default:
            false
        }
    }
}
