import SwiftUI

/// The sleep screen's clock: this phone's time, the partner's, and what the call does that a person
/// in the dark cannot see. `CallSleepScreen` places it where `CallSleepClockPlace` says.
struct CallSleepClock: View {
    let session: CallSession
    let partnerName: String
    /// Nil while the partner's time zone is hidden or unknown, and then their time does not show.
    let partnerTimeZone: TimeZone?
    let date: Date
    /// The clock covers part of the partner's video, so its words are stronger, with black behind.
    let isOverVideo: Bool
    let showsHint: Bool
    /// The sleep screen's buttons show, and the lines under the clock make way for them.
    let showsControls: Bool
    /// The microphone's Voice Isolation could cut out the partner's breathing.
    let isVoiceIsolated: Bool

    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 72

    /// Stronger over the partner's video, which is lighter than black.
    private var ink: Color {
        .paeoniaCelebration.paeoniaShade(isOverVideo ? .dense : .strong)
    }

    private var quietInk: Color {
        .paeoniaCelebration.paeoniaShade(isOverVideo ? .strong : .medium)
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: "moon.fill")
                .font(.title3)
                .foregroundStyle(quietInk)
                .accessibilityHidden(true)
            Text(date, format: .dateTime.hour().minute())
                .font(.system(size: clockSize, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(ink)
            Group {
                partnerLine
                if let endsAt = session.sleep.endsAt {
                    Text(.callsSleepEndsAt(endsAt.formatted(date: .omitted, time: .shortened)))
                }
                if case .reconnecting = session.phase {
                    Text(.callsStatusReconnecting)
                }
                deviceLines
            }
            .font(PaeoniaTypography.body)
            .foregroundStyle(ink)
            quietLines
                .foregroundStyle(quietInk)
                .opacity(showsControls ? 0 : 1)
                .accessibilityHidden(showsControls)
        }
        .multilineTextAlignment(.center)
        // Black behind the words, which only the partner's video needs.
        .background {
            if isOverVideo {
                Ellipse()
                    .fill(.black.opacity(0.5))
                    .padding(-PaeoniaSpacing.space32)
                    .blur(radius: 32)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// What the microphones and cameras do that a person in the dark cannot see: the partner's
    /// camera paused, such as when their phone locked, this person's microphone off, and this
    /// person's camera on.
    @ViewBuilder private var deviceLines: some View {
        if session.partnerMainCamera == .paused {
            Text(.callsPartnerCameraPaused(partnerName))
        }
        if session.isMuted {
            Label {
                Text(.callsSleepMuted)
            } icon: {
                Image(systemName: "mic.slash.fill")
            }
        }
        if session.camera.isOn {
            Label {
                Text(.callsSleepCameraOn)
            } icon: {
                Image(systemName: "video.fill")
            }
        }
        if isVoiceIsolated {
            Label {
                Text(.callsSleepVoiceIsolationOn)
            } icon: {
                Image(systemName: "waveform")
            }
        }
    }

    @ViewBuilder private var partnerLine: some View {
        if let partnerTimeZone {
            let time = CallNightCheck.localTime(at: date, in: partnerTimeZone)
            Text(.callsSleepPartnerTime(partnerName, time))
                .accessibilityLabel(Text(.callsPartnerTime(time, partnerName)))
        } else {
            Text(verbatim: partnerName)
        }
    }

    /// What the partner just did with sleep mode, and how to reach the buttons, under the clock
    /// while the buttons are hidden.
    private var quietLines: some View {
        Group {
            if let notice = session.sleepNotice {
                Text(notice.text(partnerName: partnerName))
                    .transition(.opacity)
            }
            if showsHint {
                Text(.callsSleepHint)
                    .transition(.opacity)
            }
        }
        .font(PaeoniaTypography.caption)
    }
}
