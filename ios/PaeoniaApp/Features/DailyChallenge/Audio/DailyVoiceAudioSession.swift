import AVFoundation
import Foundation
import os

/// Every change to the shared audio session goes through one actor, so a release
/// that is still waiting can never land on top of the next recording or playback.
/// A Paeonia call owns the session while it runs: recording fails, and playback and
/// releases leave the session as the call set it.
nonisolated enum DailyVoiceAudioSession {
    private static let errorDomain = "no.paeonia.app.dailyVoice.audioSession"
    private static let gate = Gate()
    /// Counts requests in the order callers make them. Stamped when the caller asks,
    /// not when the actor gets to it.
    private static let requests = OSAllocatedUnfairLock(initialState: 0)

    static func configureForRecording() async throws {
        guard !PaeoniaAudioSession.isCallActive else {
            throw sessionError("A call is using the microphone.")
        }
        // Asking for the session cancels any release still waiting (see `deactivate`).
        _ = nextRequest()
        try await gate.activate { session in
            // Ducking lowers the person's music while they record instead of pausing it.
            // Without Bluetooth A2DP, iOS takes the sound off headphones such as AirPods,
            // and their music moves to the speaker or pauses. The phone's microphone records.
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .duckOthers, .allowBluetoothA2DP]
            )
            // Lets the start and stop haptics play while the microphone is on. A failure
            // here only costs the haptics, so it must not block the recording.
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
    }

    /// Returns the request, which `moveToEarpiece(for:)` takes.
    static func configureForPlayback() async -> Int {
        let request = nextRequest()
        try? await gate.activate { session in
            // Ducks the person's music under the voice note instead of pausing it.
            try session.setCategory(.playback, options: [.duckOthers])
        }
        return request
    }

    /// Moves a playing voice note from the speaker to the earpiece, which iOS gives only to a session that
    /// could also record. Returns whether it did. Anyone who asked for the session after the voice note
    /// keeps it. The next playback starts on the speaker again.
    static func moveToEarpiece(for request: Int) async -> Bool {
        do {
            return try await gate.activate(for: request) { session in
                try session.setCategory(.playAndRecord, options: [.duckOthers, .allowBluetoothA2DP])
            }
        } catch {
            return false
        }
    }

    /// Whether a playing voice note comes from the phone itself, and not from headphones, a car or another
    /// speaker. False once someone has asked for the session after it, such as a recording.
    static func playsOnPhone(for request: Int) async -> Bool {
        await gate.playsOnPhone(for: request)
    }

    /// A full-screen video the person started plays with sound even with the silent switch
    /// on, and pauses their music. `deactivate` lets the music resume.
    static func configureForVideoPlayback() async {
        _ = nextRequest()
        try? await gate.activate { session in
            try session.setCategory(.playback, mode: .moviePlayback)
        }
    }

    /// Releases the session, tells apps we ducked (music, podcasts) to come back up, and
    /// returns to the app's resting `.ambient` session. Used after both recording and
    /// playback. Nothing waits for it. A recording or playback that asks for the session
    /// after this call makes the release unnecessary, and the release is skipped.
    static func deactivate() {
        let request = nextRequest()
        Task.detached(priority: .utility) {
            await gate.deactivate(request: request)
        }
    }

    private static func nextRequest() -> Int {
        requests.withLock {
            $0 += 1
            return $0
        }
    }

    static func isLatest(_ request: Int) -> Bool {
        requests.withLock { $0 } == request
    }

    private actor Gate {
        /// Skipped when someone has asked for the session since `request`, or a call has it.
        func activate(for request: Int, configure: @Sendable (AVAudioSession) throws -> Void) async throws -> Bool {
            guard DailyVoiceAudioSession.isLatest(request), !PaeoniaAudioSession.isCallActive else { return false }
            try await activate(configure: configure)
            return true
        }

        func playsOnPhone(for request: Int) -> Bool {
            guard DailyVoiceAudioSession.isLatest(request) else { return false }
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            return !outputs.isEmpty && outputs.allSatisfy {
                $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
            }
        }

        func activate(configure: @Sendable (AVAudioSession) throws -> Void) async throws {
            guard !PaeoniaAudioSession.isCallActive else { return }
            let session = AVAudioSession.sharedInstance()
            try configure(session)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.activate(options: []) { activated, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if activated {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: DailyVoiceAudioSession.sessionError(
                            "Audio session activation did not complete."
                        ))
                    }
                }
            }
        }

        func deactivate(request: Int) async {
            guard DailyVoiceAudioSession.isLatest(request), !PaeoniaAudioSession.isCallActive else { return }
            let session = AVAudioSession.sharedInstance()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.deactivate(options: [.notifyOthersOnDeactivation]) { _, _ in
                    continuation.resume()
                }
            }
            // A new request may have arrived while the release ran. Leave the
            // category it set.
            guard DailyVoiceAudioSession.isLatest(request) else { return }
            PaeoniaAudioSession.useAmbient()
        }
    }

    fileprivate static func sessionError(_ message: String) -> NSError {
        NSError(
            domain: errorDomain,
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
