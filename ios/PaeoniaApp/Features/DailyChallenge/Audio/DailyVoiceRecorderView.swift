import Foundation
import SwiftUI
import UIKit

/// Records a voice answer: tap to start, tap to stop (auto-stops at the cap). Once a
/// take exists the parent swaps in the playback preview, so this view only owns the
/// idle and recording states. Leaving the screen mid-take stops the microphone and
/// hands over what was said so far.
struct DailyVoiceRecorderView: View {
    let onRecorded: (URL, Int) -> Void
    var isCompact = false
    var onRecordingChange: (Bool) -> Void = { _ in }

    @Environment(\.dailyAnswerComposerColors) private var colors

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .largeTitle) private var buttonSize: CGFloat = 84
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// A voice answer cannot record while a call is on.
    @Environment(CallCenter.self) private var callCenter: CallCenter?
    @State private var recorder = DailyVoiceRecorder()
    /// The last take handed to `onRecorded`, so the phase change and the disappear
    /// path can never deliver the same take twice.
    @State private var deliveredURL: URL?
    /// Set when the button is tapped during a call, which explains why nothing records. Each
    /// tap starts the hint's time again.
    @State private var callRecordHint: UUID?

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if isCompact {
                HStack(spacing: PaeoniaSpacing.space12) {
                    recordButton
                    caption
                    Spacer(minLength: 0)
                }
            } else {
                recordButton
                caption
            }

            if recorder.setback == .takeTooShort {
                message(.dailyChallengeVoiceTooShort)
            }

            if recorder.setback == .permissionDenied {
                message(.dailyChallengeVoicePermissionDenied)

                Button(action: openSettings) {
                    Text(.commonOpenSettings)
                }
                .buttonStyle(.paeoniaPressableIcon)
                .foregroundStyle(colors.accent)
                .frame(minHeight: 44)
                .accessibilityIdentifier("daily.answer.voice.openSettings")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PaeoniaSpacing.space8)
        .onChange(of: recorder.phase) { _, phase in
            onRecordingChange(phase == .starting || phase == .recording)
            if phase == .recorded {
                deliverTake()
            }
        }
        .onChange(of: recorder.setback) { _, setback in
            switch setback {
            case .startFailed:
                bannerCenter.show(.error(message: String(localized: .dailyVoiceErrorStartFailed)))
            case .takeTooShort:
                // The take vanished, so tell VoiceOver users why.
                AccessibilityNotification.Announcement(String(localized: .dailyChallengeVoiceTooShort)).post()
            case .permissionDenied, nil:
                break
            }
        }
        .task(id: callRecordHint) {
            guard callRecordHint != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { callRecordHint = nil }
        }
        .onDisappear {
            // `onChange` no longer fires once the view is gone, so hand the take over here.
            recorder.finishForDisappear()
            deliverTake()
            onRecordingChange(false)
        }
    }

    private var isRecording: Bool {
        recorder.phase == .recording
    }

    /// A take that is already going can still stop.
    private var isBlockedByCall: Bool {
        callCenter?.isInCall == true && !isRecording
    }

    private var recordingClock: String {
        "\(voiceClock(recorder.elapsed)) / \(voiceClock(recorder.maxDuration))"
    }

    private var tint: Color {
        isRecording ? .paeoniaRecording : colors.accent
    }

    /// A large round button: tap to start, tap again to stop. It breathes while the
    /// microphone is on.
    private var recordButton: some View {
        Button(action: toggle) {
            Image(systemName: isRecording ? "stop.circle.fill" : "mic.circle.fill")
                .font(.system(size: isCompact ? 44 : min(buttonSize, 120)))
                .symbolRenderingMode(.palette)
                .foregroundStyle(colors.control, tint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.breathe, isActive: isRecording && !reduceMotion)
                .shadow(color: tint.paeoniaShade(.medium), radius: 20)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(recorder.phase == .starting)
        .accessibilityLabel(Text(isRecording ? .dailyChallengeVoiceStopRecording : .dailyChallengeVoiceRecord))
        .accessibilityValue(isRecording ? voiceClock(recorder.elapsed) : "")
        .accessibilityIdentifier("daily.answer.voice.record")
    }

    /// "Tap to record", or the running clock while recording. The button already
    /// speaks both, so VoiceOver skips this line.
    private var caption: some View {
        Group {
            if isRecording {
                HStack(spacing: PaeoniaSpacing.space8) {
                    RecordingDot()
                    Text(recordingClock)
                        .monospacedDigit()
                        .foregroundStyle(colors.foreground)
                }
            } else if callRecordHint != nil {
                Text(.callsRecordAfterCall)
                    .foregroundStyle(colors.secondary)
            } else {
                Text(.dailyChallengeVoiceRecord)
                    .foregroundStyle(colors.secondary)
            }
        }
        .font(PaeoniaTypography.body)
        // The button speaks "Record" and the clock. The call's reason is announced on the tap.
        .accessibilityHidden(true)
    }

    private func message(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(colors.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle() {
        guard !isBlockedByCall else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { callRecordHint = UUID() }
            AccessibilityNotification.Announcement(String(localized: .callsRecordAfterCall)).post()
            return
        }
        onRecordingChange(!isRecording)
        switch recorder.phase {
        case .recording:
            recorder.stopRecording()
        case .idle, .recorded:
            Task {
                await recorder.startRecording()
                onRecordingChange(recorder.phase == .starting || recorder.phase == .recording)
            }
        case .starting:
            break
        }
    }

    private func deliverTake() {
        guard
            recorder.phase == .recorded,
            let url = recorder.recordedURL,
            let durationMs = recorder.recordedDurationMs,
            deliveredURL != url
        else { return }
        deliveredURL = url
        onRecorded(url, durationMs)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }
}
