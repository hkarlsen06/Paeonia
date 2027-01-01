import SwiftUI
import VoiceGlowKit

/// The bar that shows while a voice message records: the bin, the running clock and Stop. The
/// chat's composer and the call's no-answer screen share it.
struct VoiceRecordingBar: View {
    let elapsed: TimeInterval
    let maxDuration: TimeInterval
    /// The recorder waits for the microphone, so Stop shows a spinner.
    let isStarting: Bool
    let isRecording: Bool
    /// How loud the microphone is right now, from 0 to 1, for the glow.
    let level: () -> Double
    let discard: () -> Void
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        elapsed: TimeInterval, maxDuration: TimeInterval, isStarting: Bool, isRecording: Bool,
        level: @escaping () -> Double, discard: @escaping () -> Void, stop: @escaping () -> Void
    ) {
        self.elapsed = elapsed
        self.maxDuration = maxDuration
        self.isStarting = isStarting
        self.isRecording = isRecording
        self.level = level
        self.discard = discard
        self.stop = stop
    }

    init(recorder: DailyVoiceRecorder, discard: @escaping () -> Void, stop: @escaping () -> Void) {
        self.init(
            elapsed: recorder.elapsed, maxDuration: recorder.maxDuration, isStarting: recorder.phase == .starting,
            isRecording: recorder.phase == .recording, level: recorder.liveLevel, discard: discard, stop: stop)
    }

    static let controlHeight = PaeoniaSpacing.buttonHeight
    static let cornerRadius = PaeoniaRadius.composer

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            VoiceBarButton(
                systemImage: "trash", label: .dailyChatComposerDeleteRecording, isProminent: false,
                tint: .paeoniaDestructive, action: discard)

            HStack(spacing: PaeoniaSpacing.space8) {
                RecordingDot()
                Text(verbatim: "\(voiceClock(elapsed)) / \(voiceClock(maxDuration))")
                    .font(PaeoniaTypography.body.monospacedDigit())
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(.dailyChatComposerRecording))
            .accessibilityValue(Text(.dailyChallengeVoiceTimeOfTotal(voiceClock(elapsed), voiceClock(maxDuration))))

            VoiceBarButton(
                systemImage: "stop.fill", label: .dailyChallengeVoiceStopRecording, isProminent: true,
                isBusy: isStarting, action: stop)
        }
        .padding(.horizontal, PaeoniaSpacing.space4)
        .frame(minHeight: Self.controlHeight)
        .paeoniaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        // The glow rises with the voice, from the recorder's own meter, so no second
        // microphone tap runs beside the recording.
        .voiceGlow(
            levelProvider: level,
            active: isRecording && !reduceMotion,
            colorVariant: .sunset,
            cornerRadius: Self.cornerRadius,
            options: Self.recordingGlow
        )
    }

    /// The kit's chat input preset is tuned for a taller field. On this one-line bar it
    /// fills the whole bar and washes over the clock, so it rises half as far.
    private static let recordingGlow: VoiceGlowOptions = {
        var options = VoiceGlowOptions()
        options.reach = 0.6
        options.strength = 0.85
        return options
    }()
}

/// A finished take before it is sent: the bin, the take to listen to, and Send. The chat puts the
/// take's text version above them, in the same glass.
struct VoiceReviewRow<TextVersion: View>: View {
    /// The take's audio. Nil while it cannot be read, and then nothing plays.
    let audio: Data?
    let durationMs: Int?
    var isSending = false
    var canSend = true
    let discard: () -> Void
    let send: () -> Void
    @ViewBuilder let textVersion: TextVersion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            textVersion
            controls
        }
        .frame(minHeight: VoiceRecordingBar.controlHeight)
        .paeoniaGlassEffect(
            .regular, in: RoundedRectangle(cornerRadius: VoiceRecordingBar.cornerRadius, style: .continuous))
    }

    private var controls: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            VoiceBarButton(
                systemImage: "trash", label: .dailyChatComposerDeleteRecording, isProminent: false,
                tint: .paeoniaDestructive, action: discard)
            if let audio {
                DailyVoicePlaybackView(source: .data(audio), fallbackDurationMs: durationMs, isInBar: true)
            } else {
                // Full width before the take is read, or the glass stretches past the screen as it grows.
                Spacer(minLength: 0)
            }
            VoiceBarButton(
                systemImage: "arrow.up", label: .dailyChatComposerSendRecording, isProminent: true,
                isBusy: isSending, action: send)
            .disabled(!canSend)
        }
        .padding(PaeoniaSpacing.space4)
    }
}

extension VoiceReviewRow where TextVersion == EmptyView {
    init(
        audio: Data?, durationMs: Int?, isSending: Bool, discard: @escaping () -> Void, send: @escaping () -> Void
    ) {
        self.init(audio: audio, durationMs: durationMs, isSending: isSending, discard: discard, send: send) {
            EmptyView()
        }
    }
}

struct VoiceBarButton: View {
    let systemImage: String
    let label: LocalizedStringResource
    let isProminent: Bool
    var tint: Color = .paeoniaAccentPrimary
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(PaeoniaCircularButtonStyle(isProminent: isProminent, tint: tint, isLoading: isBusy))
        .disabled(isBusy)
        .accessibilityLabel(Text(label))
    }
}
