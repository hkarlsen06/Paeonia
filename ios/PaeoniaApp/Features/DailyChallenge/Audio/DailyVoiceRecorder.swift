import AVFoundation
import Foundation
import Observation

/// Records a short voice answer to a local m4a file. Caps the take at ~60 seconds,
/// tracks elapsed time for the UI, and supports re-recording before sending. Takes under
/// one second are thrown away. Playback and uploading are handled elsewhere, this only
/// captures.
@Observable
final class DailyVoiceRecorder {
    enum Phase: Equatable {
        case idle
        /// Waiting for microphone permission and the audio session. A second start is
        /// ignored while in this phase.
        case starting
        case recording
        case recorded
    }

    /// Why the last try gave no recording.
    enum Setback: Equatable {
        case permissionDenied
        case startFailed
        /// The take was under the minimum length and got thrown away.
        case takeTooShort
    }

    /// The backend rejects empty audio, so a shorter take would never finish sending.
    nonisolated static let minimumDurationMs = 1_000

    nonisolated static func isUsableTake(durationMs: Int) -> Bool {
        durationMs >= minimumDurationMs
    }

    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var recordedURL: URL?
    private(set) var recordedDurationMs: Int?
    /// A denied microphone stays until a start is granted, so the notice does not
    /// flicker while the permission check runs. The others clear on the next start.
    private(set) var setback: Setback?

    let maxDuration: TimeInterval = 60

    private var recorder: AVAudioRecorder?
    private var tickTask: Task<Void, Never>?
    private let temporaryDirectory: URL
    @ObservationIgnored nonisolated(unsafe) private var callObserver: (any NSObjectProtocol)?

    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.temporaryDirectory = temporaryDirectory
        // A call that starts or rings takes the microphone. The take so far is kept, so the
        // person can send it after the call. The engine posts this on the main thread before it
        // touches the audio session.
        callObserver = NotificationCenter.default.addObserver(
            forName: PaeoniaAudioSession.callWillTakeAudio, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishForDisappear() }
        }
    }

    deinit {
        if let callObserver {
            NotificationCenter.default.removeObserver(callObserver)
        }
    }

    func startRecording() async {
        guard phase == .idle || phase == .recorded else { return }
        let previousPhase = phase
        phase = .starting
        if setback != .permissionDenied {
            setback = nil
        }

        let granted = await AVAudioApplication.requestRecordPermission()
        // The screen can go away while the permission prompt is up.
        guard phase == .starting else { return }
        guard granted else {
            setback = .permissionDenied
            phase = previousPhase
            return
        }
        setback = nil
        discardRecordedFile()
        recordedDurationMs = nil
        elapsed = 0

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("daily-voice-\(UUID().uuidString).m4a")

        do {
            try await Self.activateRecordingSession()
            guard phase == .starting else {
                deactivateSession()
                return
            }

            let recorder = try AVAudioRecorder(url: url, settings: Self.recordingSettings)
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: maxDuration) else {
                abortStart(removing: url)
                return
            }

            self.recorder = recorder
            recordedURL = url
            phase = .recording
            PaeoniaHaptics.selection()
            startTicking()
        } catch {
            abortStart(removing: url)
        }
    }

    /// Mono HE-AAC at 32 kbps, which sounds as clear for a voice as plain AAC at about half
    /// the size: 78 KB instead of 139 KB for 10 seconds of speech.
    private static let recordingSettings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC_HE),
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 32_000,
    ]

    /// How loud the microphone is right now, from 0 to 1, for the recording glow. Each
    /// call reads the recorder's meter again, so call it at most once a frame.
    func liveLevel() -> Double {
        guard phase == .recording, let recorder else { return 0 }
        recorder.updateMeters()
        // VoiceGlowKit's own meter turns an RMS amplitude into a level with a gain of 15.5,
        // so a voice at speaking distance (0.03 to 0.2) fills most of the range.
        let rms = pow(10, Double(recorder.averagePower(forChannel: 0)) / 20)
        return min(1, rms * 15.5)
    }

    func stopRecording() {
        guard phase == .recording, let recorder else { return }
        finishRecording(duration: recorder.currentTime)
    }

    /// Called when the screen goes away. A live take stops and is kept, so the caller can
    /// hand it on. A start that is still waiting is cancelled, so the microphone never
    /// turns on for a screen that is gone.
    func finishForDisappear() {
        switch phase {
        case .recording:
            stopRecording()
        case .starting:
            phase = .idle
        case .idle, .recorded:
            break
        }
    }

    func restoreRecording(data: Data, durationMs: Int) throws {
        guard phase == .idle else { return }
        let url = temporaryDirectory.appendingPathComponent("daily-voice-\(UUID()).m4a")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        recordedURL = url
        recordedDurationMs = durationMs
        elapsed = Double(durationMs) / 1_000
        phase = .recorded
    }

    /// Throws away the current take so the user can record again.
    func reset() {
        if phase == .recording {
            recorder?.stop()
            deactivateSession()
        }
        recorder = nil
        tickTask?.cancel()
        tickTask = nil
        discardRecordedFile()
        recordedDurationMs = nil
        elapsed = 0
        if setback != .permissionDenied {
            setback = nil
        }
        phase = .idle
    }

    private func finishRecording(duration: TimeInterval) {
        guard phase == .recording else { return }
        recorder?.stop()
        recorder = nil
        tickTask?.cancel()
        tickTask = nil
        deactivateSession()

        let captured = min(max(duration, elapsed), maxDuration)
        let durationMs = Int((captured * 1_000).rounded())
        guard Self.isUsableTake(durationMs: durationMs) else {
            PaeoniaHaptics.validationError()
            discardRecordedFile()
            recordedDurationMs = nil
            elapsed = 0
            setback = .takeTooShort
            phase = .idle
            return
        }

        PaeoniaHaptics.selection()
        recordedDurationMs = durationMs
        elapsed = captured
        phase = .recorded
    }

    /// A start that failed after the microphone was granted: drop any empty file and
    /// release the audio session so the user's music can resume.
    private func abortStart(removing url: URL) {
        try? FileManager.default.removeItem(at: url)
        deactivateSession()
        setback = .startFailed
        phase = .idle
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, phase == .recording, let recorder else { return }
                if recorder.isRecording {
                    elapsed = recorder.currentTime
                } else {
                    // The recorder auto-stopped at the maximum duration.
                    finishRecording(duration: elapsed)
                    return
                }
            }
        }
    }

    /// Configures and activates shared audio session without blocking the main
    /// thread on synchronous activation.
    nonisolated private static func activateRecordingSession() async throws {
        try await DailyVoiceAudioSession.configureForRecording()
    }

    /// Before iOS 27, deactivating the session blocks its caller, so the helper
    /// runs it on a background task. Nothing waits for it, because the recorder
    /// has already stopped.
    private func deactivateSession() {
        DailyVoiceAudioSession.deactivate()
    }

    private func discardRecordedFile() {
        if let url = recordedURL {
            try? FileManager.default.removeItem(at: url)
        }
        recordedURL = nil
    }
}
