import SwiftUI

extension ThreadChatComposer {
    /// The microphone, with the camera for a view-once photo or video after it. Each circle sits
    /// in a 44 point target, so with no spacing the gap between them matches their inset from
    /// the end of the field.
    var microphoneAndCamera: some View {
        HStack(spacing: 0) {
            VoiceBarButton(
                systemImage: "mic.fill",
                label: .dailyChatComposerRecord,
                isProminent: false,
                action: startRecording
            )
            if let onOpenCamera {
                VoiceBarButton(
                    systemImage: "camera.fill",
                    label: .chatViewOnceCameraButton,
                    isProminent: false,
                    action: { onOpenCamera(.viewOnce) }
                )
                .accessibilityIdentifier("chat.composer.viewOnceCamera")
            }
        }
    }

    // MARK: - Voice

    var recordingBar: some View {
        VoiceRecordingBar(recorder: recorder, discard: discardRecording, stop: stopRecording)
    }

    var reviewBar: some View {
        VoiceReviewRow(
            audio: recordedPreviewData,
            durationMs: recorder.recordedDurationMs,
            isSending: isSubmitting,
            canSend: !PhotoDescription.isTooLong(voiceTranscript),
            discard: discardRecording,
            send: { Task { await sendRecording() } },
            textVersion: { textVersion }
        )
    }

    private var textVersion: some View {
        VoiceTranscriptEntry(text: voiceTranscript) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(.mediaAccessibilityTranscript)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityHidden(true)
                PaeoniaMultilineTextField(
                    text: $voiceTranscript,
                    label: .mediaAccessibilityTranscript,
                    prompt: Text(.chatVoiceTranscriptPrompt).foregroundStyle(.paeoniaTextSecondary)
                )
                .accessibilityHint(Text(.mediaAccessibilityTranscriptHint))
                .textFieldStyle(.plain)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2...4 : 1...4)
                if PhotoDescription.isTooLong(voiceTranscript) {
                    Text(.mediaAccessibilityTooLong)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaErrorText)
                }
            }
        }
        .padding(.top, PaeoniaSpacing.space12)
        .padding(.bottom, PaeoniaSpacing.space8)
        .padding(.horizontal, PaeoniaSpacing.space16)
    }

    func startRecording() {
        guard !isRecordingBlockedByCall else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { callRecordHint = UUID() }
            AccessibilityNotification.Announcement(String(localized: .callsRecordAfterCall)).post()
            return
        }
        isFocused = false
        Task { await recorder.startRecording() }
    }

    private func stopRecording() {
        switch recorder.phase {
        case .recording:
            recorder.stopRecording()
        case .starting:
            // Nothing is recorded yet, so there is nothing to send.
            recorder.reset()
        case .idle, .recorded:
            break
        }
    }

    func refreshRecordedPreviewData() {
        recordedPreviewData = recorder.recordedURL.flatMap { try? Data(contentsOf: $0) }
    }

    private func discardRecording() {
        voiceDraftEditing?.discard()
        recordedPreviewData = nil
        recorder.reset()
        voiceTranscript = ""
    }

    func sendRecording() async {
        guard !isSubmitting, let url = recorder.recordedURL, let durationMs = recorder.recordedDurationMs else {
            return
        }
        guard !PhotoDescription.isTooLong(voiceTranscript) else { return }
        let sentTranscript = voiceTranscript
        isSubmitting = true
        guard await onSendVoice(url, durationMs, voiceTranscript) else {
            isSubmitting = false
            return
        }
        if recorder.recordedURL == url, voiceTranscript == sentTranscript {
            voiceDraftEditing?.discard()
            recordedPreviewData = nil
            voiceTranscript = ""
            // The message keeps its own copy. Keep a take or transcript changed during the send.
            recorder.reset()
        }
        isSubmitting = false
    }

    func saveRecordingDraft() {
        guard recorder.phase == .recorded, let url = recorder.recordedURL,
              let durationMs = recorder.recordedDurationMs else { return }
        do {
            let audio = try recordedPreviewData ?? Data(contentsOf: url)
            let draft = ThreadChatVoiceDraft(audio: audio, durationMs: durationMs, transcript: voiceTranscript)
            _ = voiceDraftEditing?.save(draft)
        } catch {
            bannerCenter.show(.error(
                title: String(localized: .chatPhotoDraftSaveFailedTitle),
                message: String(localized: .chatVoiceDraftSaveFailedMessage)
            ))
        }
    }

    func restoreRecording() {
        voiceDraftEditing = beginVoiceDraft()
        guard recorder.phase == .idle, let draft = voiceDraftEditing?.draft else { return }
        do {
            voiceTranscript = draft.transcript
            try recorder.restoreRecording(data: draft.audio, durationMs: draft.durationMs)
            recordedPreviewData = draft.audio
        } catch {
            // The durable copy remains available for a later retry.
            bannerCenter.show(.error(message: String(localized: .chatVoiceDraftRestoreFailed)))
        }
    }
}
