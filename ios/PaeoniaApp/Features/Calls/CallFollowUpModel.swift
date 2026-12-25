import Observation
import SwiftUI
import UIKit

/// What a developer scenario shows on the no-answer screen in place of a live recorder and chat.
nonisolated struct CallFollowUpPreview: Equatable, Sendable {
    /// The partner's saved reply.
    var reply: String?
    /// A voice message recording that has run this long.
    var recordingElapsed: TimeInterval?
}

extension EnvironmentValues {
    @Entry var callFollowUpPreview: CallFollowUpPreview?
}

/// The no-answer screen of an outgoing call: Call again, a voice message recorded on the screen
/// itself, a video recorded with the camera over it, and the reply the partner declined with. The
/// overlay keeps one for the signed-in app, and `CallOverlayModel` tells it when such a screen
/// shows and goes.
///
/// The screen stays for 60 seconds unless the person acts (`CallEngine.noAnswerLinger`). A
/// recording keeps it open. A voice take that is still unsent when the screen goes, because a call
/// started or rang, becomes the voice draft of "Just us". When "Just us" already has a voice draft,
/// or the draft does not save, the take stays in the recorder, and Voice message shows it the next
/// time instead of recording. A video take stays in the camera the same way, and shows again the
/// next time the person taps Video.
@MainActor
@Observable
final class CallFollowUpModel {
    enum Notice: Equatable {
        case stillFinishing
        case microphoneDenied
        case recordingFailed
        case tooShort
        case voiceSent
        case voiceNotSaved
        case videoSent

        var text: LocalizedStringResource {
            switch self {
            case .stillFinishing: .callsNoAnswerStillFinishing
            case .microphoneDenied: .callsNoAnswerMicrophoneDenied
            case .recordingFailed: .dailyVoiceErrorStartFailed
            case .tooShort: .dailyChallengeVoiceTooShort
            case .voiceSent: .callsNoAnswerVoiceSent
            case .voiceNotSaved: .callsNoAnswerVoiceNotSaved
            case .videoSent: .callsNoAnswerVideoSent
            }
        }
    }

    /// What the bottom of the screen shows.
    enum Stage: Equatable {
        case choices
        case recording
        case review
    }

    let center: CallCenter
    let recorder = DailyVoiceRecorder()
    /// Who sends. Nil without a couple, and then the screen offers only Call again.
    var account: CallFollowUp.Account?
    var partnerUserID: UUID?
    var preview: CallFollowUpPreview?
    /// The call whose no-answer screen shows. Nil while none does.
    private(set) var callID: UUID?
    /// The partner's reply in "Just us" since the call ended.
    private(set) var partnerReply: String?
    private(set) var notice: Notice?
    /// The person tapped Voice message and the phone still lets go of the call's audio.
    private(set) var isPreparingVoice = false
    /// The same for Video.
    private(set) var isPreparingVideo = false
    /// The video message camera. It stays after its screen went while a take waits in it.
    private(set) var video: CallVideoMessage?
    /// The camera covers the no-answer screen.
    private(set) var isVideoOpen = false
    private(set) var isSending = false
    /// The finished take, read once for playback.
    private(set) var takeAudio: Data?
    private var isVoiceOpen = false
    @ObservationIgnored private var replyWatch: Task<Void, Never>?
    @ObservationIgnored private var noticeClear: Task<Void, Never>?
    @ObservationIgnored private var linger: Task<Void, Never>?

    init(center: CallCenter) {
        self.center = center
    }

    var canSend: Bool {
        account != nil
    }

    var stage: Stage {
        if preview?.recordingElapsed != nil { return .recording }
        guard isVoiceOpen else { return .choices }
        switch recorder.phase {
        case .starting, .recording: return .recording
        case .recorded: return .review
        case .idle: return .choices
        }
    }

    var shownReply: String? {
        preview?.reply ?? partnerReply
    }

    /// A recording or a take is on the screen, so a swipe down must not close it.
    var isBusy: Bool {
        stage != .choices || isVideoOpen || isSending
    }

    // MARK: The screen comes and goes

    /// The no-answer screen of the call `callID` shows.
    func begin(callID: UUID) {
        guard self.callID != callID else { return }
        end()
        self.callID = callID
        guard let account else { return }
        replyWatch = Task { [weak self, partnerUserID] in
            for await reply in CallFollowUp.partnerReplies(to: callID, account: account, partnerUserID: partnerUserID) {
                guard let self, self.callID == callID else { return }
                if partnerReply != reply {
                    partnerReply = reply
                    if let reply, UIAccessibility.isVoiceOverRunning {
                        AccessibilityNotification.Announcement(reply).post()
                    }
                }
            }
        }
    }

    /// The screen went away. A recording stops, and an unsent take becomes the voice draft of
    /// "Just us" or stays for the next Voice message.
    func end() {
        guard callID != nil else { return }
        callID = nil
        replyWatch?.cancel()
        replyWatch = nil
        linger?.cancel()
        linger = nil
        noticeClear?.cancel()
        noticeClear = nil
        recorder.finishForDisappear()
        // `sendVoice` still holds a take it is sending, and keeps it as a draft only if that fails.
        if !isSending, recorder.phase != .recorded || keepTakeAsDraft() {
            recorder.reset()
        }
        video?.suspend()
        if video?.holdsTake != true { video = nil }
        isVideoOpen = false
        isPreparingVideo = false
        isVoiceOpen = false
        isPreparingVoice = false
        isSending = false
        takeAudio = nil
        partnerReply = nil
        notice = nil
    }

    /// The app left the foreground, which closes the screen unless a take waits on it.
    func appLeftForeground() {
        guard callID != nil else { return }
        recorder.finishForDisappear()
        // The system stops a video that records when the app leaves, and keeps it.
        // A take kept from an earlier screen does not show on this one, so it keeps nothing open.
        if stage != .review, !isVideoOpen {
            closeScreen()
        }
    }

    /// Closes the no-answer screen, as a swipe down does.
    func closeScreen() {
        center.engine.dismissEnded()
    }

    // MARK: Voice message

    /// Records only once the ended call holds no audio any more (`CallEngine.releaseAudio`).
    func startVoice() {
        guard let callID, canSend, !isPreparingVoice, !isPreparingVideo, stage == .choices else { return }
        show(nil)
        isPreparingVoice = true
        Task {
            let isReleased = await center.engine.releaseAudio(of: callID)
            isPreparingVoice = false
            guard self.callID == callID else { return }
            guard isReleased else {
                show(.stillFinishing)
                return
            }
            // The screen now stays for as long as the recording and its take need it.
            center.engine.holdEnded()
            isVoiceOpen = true
            guard !reviewKeptTake() else { return }
            await recorder.startRecording()
            guard self.callID == callID else { return }
            switch recorder.setback {
            case .permissionDenied: voiceClosed(showing: .microphoneDenied)
            case .startFailed: voiceClosed(showing: .recordingFailed)
            case .takeTooShort, nil: break
            }
        }
    }

    func stopVoice() {
        switch recorder.phase {
        case .recording:
            recorder.stopRecording()
        case .starting:
            // Nothing is recorded yet, so there is nothing to send.
            recorder.reset()
        case .idle, .recorded:
            break
        }
        recorderChanged()
    }

    /// Follows the recorder: a take that stopped by itself at its limit goes to review, and one
    /// that was too short goes back to the choices.
    func recorderChanged() {
        guard isVoiceOpen else { return }
        switch recorder.phase {
        case .recorded:
            if takeAudio == nil { takeAudio = recorder.recordedURL.flatMap { try? Data(contentsOf: $0) } }
        case .idle:
            voiceClosed(showing: recorder.setback == .takeTooShort ? .tooShort : notice)
        case .starting, .recording:
            break
        }
    }

    func discardVoice() {
        recorder.reset()
        voiceClosed(showing: nil)
    }

    func sendVoice() {
        guard let account, let callID, !isSending, let url = recorder.recordedURL,
              let durationMs = recorder.recordedDurationMs
        else { return }
        isSending = true
        Task {
            defer { if self.callID == callID { isSending = false } }
            do {
                let data = try takeAudio ?? Data(contentsOf: url)
                try await CallFollowUp.sendVoice(data: data, durationMs: durationMs, replyingTo: callID, from: account)
            } catch {
                if self.callID == callID {
                    show(.voiceNotSaved, clears: false)
                } else if recorder.recordedURL == url, keepTakeAsDraft() {
                    recorder.reset()
                }
                return
            }
            guard self.callID == callID else {
                if recorder.recordedURL == url { recorder.reset() }
                return
            }
            PaeoniaHaptics.selection()
            recorder.reset()
            takeAudio = nil
            isVoiceOpen = false
            show(.voiceSent, clears: false)
            // Long enough to read that it was sent, then the screen closes.
            try? await Task.sleep(for: .seconds(1.5))
            if notice == .voiceSent { closeScreen() }
        }
    }

    /// Back to the choices, where the screen closes by itself again after its 60 seconds.
    fileprivate func voiceClosed(showing notice: Notice?) {
        isVoiceOpen = false
        takeAudio = nil
        show(notice)
        guard let callID else { return }
        linger?.cancel()
        linger = Task { [weak self] in
            try? await Task.sleep(for: CallEngine.noAnswerLinger)
            guard !Task.isCancelled, let self, self.callID == callID, stage == .choices, !isPreparingVoice
            else { return }
            closeScreen()
        }
    }

    fileprivate func show(_ notice: Notice?, clears: Bool = true) {
        self.notice = notice
        noticeClear?.cancel()
        guard let notice else { return }
        AccessibilityNotification.Announcement(String(localized: notice.text)).post()
        guard clears else { return }
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.notice == notice else { return }
            self.notice = nil
        }
    }
}

extension CallFollowUpModel {
    /// Opens the camera only once the ended call holds no audio any more, like `startVoice`.
    func startVideo() {
        guard let callID, canSend, !isPreparingVoice, !isPreparingVideo, stage == .choices else { return }
        show(nil)
        isPreparingVideo = true
        Task {
            let isReleased = await center.engine.releaseAudio(of: callID)
            isPreparingVideo = false
            guard self.callID == callID else { return }
            guard isReleased else {
                show(.stillFinishing)
                return
            }
            center.engine.holdEnded()
            // A take a new call interrupted still waits in its camera.
            let camera = self.video ?? CallVideoMessage()
            self.video = camera
            isVideoOpen = true
            await camera.open()
        }
    }

    func sendVideo() {
        guard let account, let callID, let video else { return }
        Task {
            guard await video.send(replyingTo: callID, from: account) else { return }
            PaeoniaHaptics.selection()
            finishVideo(showing: .videoSent)
            try? await Task.sleep(for: .seconds(1.5))
            if notice == .videoSent { closeScreen() }
        }
    }

    /// The person closed the camera, which throws its take away.
    func closeVideo() {
        finishVideo(showing: nil)
    }

    fileprivate func finishVideo(showing notice: Notice?) {
        video?.close()
        video = nil
        isVideoOpen = false
        voiceClosed(showing: notice)
        if notice == .videoSent { show(notice, clears: false) }
    }

    /// Shows the take an earlier screen could not save as the voice draft. False when none
    /// waits, or a privacy purge removed its file since.
    fileprivate func reviewKeptTake() -> Bool {
        guard recorder.phase == .recorded else { return false }
        guard let url = recorder.recordedURL, FileManager.default.fileExists(atPath: url.path) else {
            recorder.reset()
            return false
        }
        recorderChanged()
        return true
    }

    /// Saves an unsent take as the voice draft of "Just us", where the chat's composer shows it.
    /// A draft that already waits there, or one that cannot be read, stays. Returns whether the
    /// take is saved, and only then may the recorder let go of it.
    fileprivate func keepTakeAsDraft() -> Bool {
        guard let account, recorder.phase == .recorded, let url = recorder.recordedURL,
              let durationMs = recorder.recordedDurationMs,
              let audio = takeAudio ?? (try? Data(contentsOf: url))
        else { return false }
        let store = FileThreadChatVoiceDraftStore.shared
        let generation = store.generation
        let key = ThreadChatVoiceDraftKey(ownerUserID: account.userID, coupleID: account.coupleID, subject: .couple)
        let existing: ThreadChatVoiceDraft?
        do {
            existing = try store.read(key, generation: generation)
        } catch {
            return false
        }
        guard existing == nil, let writerID = store.beginEditing(key, generation: generation) else { return false }
        let draft = ThreadChatVoiceDraft(audio: audio, durationMs: durationMs, transcript: "")
        return (try? store.save(draft, for: key, generation: generation, writerID: writerID)) == true
    }
}
