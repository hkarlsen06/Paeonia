import SwiftUI

/// What the call screen offers after the partner did not answer: Call again, a voice message
/// recorded right here with the chat composer's recording bar, and Video message, which opens the
/// camera over the screen (`CallVideoMessageRecorder`). The partner's reply from "Just us" shows above
/// them, such as the message they declined with.
struct CallNoAnswerActions: View {
    let model: CallFollowUpModel
    let partnerName: String
    /// Closes this screen and calls again through `CallStarter`, so the night question applies.
    let callAgain: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Namespace private var glassNamespace

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if let reply = model.shownReply {
                replyLine(reply)
            }
            notices
            // Voice message's glass stretches into the recording bar, and the bar into the take.
            // The stages overlap while they change, so it does so in place.
            GlassEffectContainer {
                ZStack {
                    switch model.stage {
                    case .choices: choices
                    case .recording: recordingBar
                    case .review: reviewRow
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.composerBar, value: model.stage)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.notice)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.shownReply)
        .onChange(of: model.recorder.phase) { model.recorderChanged() }
    }

    /// "Robin: I'll call you in 10 min", as "Just us" has it.
    private func replyLine(_ reply: String) -> some View {
        Text(.callsNoAnswerReply(partnerName, reply))
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .paeoniaGlassEffect(
                .regular, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous)
            )
            .transition(.opacity)
            .accessibilityIdentifier("calls.noAnswer.reply")
    }

    @ViewBuilder
    private var notices: some View {
        if let notice = model.notice {
            Text(notice.text)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
        if model.notice == .microphoneDenied {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text(.commonOpenSettings)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
    }

    private var recordingBar: some View {
        VoiceRecordingBar(
            elapsed: model.preview?.recordingElapsed ?? model.recorder.elapsed,
            maxDuration: model.recorder.maxDuration,
            isStarting: model.recorder.phase == .starting,
            isRecording: model.preview?.recordingElapsed != nil || model.recorder.phase == .recording,
            level: level,
            discard: model.discardVoice,
            stop: model.stopVoice
        )
        .glassEffectID(Self.voiceGlass, in: glassNamespace)
    }

    private var reviewRow: some View {
        VoiceReviewRow(
            audio: model.takeAudio,
            durationMs: model.recorder.recordedDurationMs,
            isSending: model.isSending,
            discard: model.discardVoice,
            send: model.sendVoice
        )
        .glassEffectID(Self.voiceGlass, in: glassNamespace)
    }

    private static let voiceGlass = "voice"

    /// A scenario's recording shows a steady glow, since no microphone runs.
    private var level: () -> Double {
        if model.preview?.recordingElapsed != nil { return { 0.5 } }
        return model.recorder.liveLevel
    }

    private var choices: some View {
        HStack(alignment: .top, spacing: 0) {
            if model.canSend {
                CallControlButton(
                    systemImage: "waveform", title: .callsNoAnswerVoiceMessage, isBusy: model.isPreparingVoice,
                    identifier: "calls.noAnswer.voiceMessage", action: model.startVoice)
                .glassEffectID(Self.voiceGlass, in: glassNamespace)
            }
            CallControlButton(
                systemImage: "phone.fill", title: .callsNoAnswerCallAgain, fill: .paeoniaSuccess,
                identifier: "calls.noAnswer.callAgain", action: callAgain)
            if model.canSend {
                CallControlButton(
                    systemImage: "video.fill", title: .callsNoAnswerVideo, isBusy: model.isPreparingVideo,
                    identifier: "calls.noAnswer.video", action: model.startVideo)
            }
        }
    }
}
