import SwiftUI

/// The call screen in sleep mode, over the full call screen while the call is under way. True
/// black, with this phone's time, the partner's name and their time while their time zone is known,
/// and when the call ends by itself, all in a dim warm color that barely lights a dark room. While
/// the partner's camera sends, their video shows behind the clock under black at `videoDim`. A tap
/// shows Mute, Camera, Timer, Wake up and End for 4 seconds, with the chevron that shrinks the call
/// and, while this person's camera is on, what it sends. Someone who uses VoiceOver, Switch Control
/// or the Extra controls setting keeps them on screen. The clock moves a few points each minute, for
/// a screen that stays on all night: sleep mode keeps it awake (`CallCenter.keepsScreenAwake`), and
/// the person can lock the phone themselves. The app never changes the screen's brightness, because
/// that change would outlive the call until the phone locks.
struct CallSleepScreen: View {
    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    /// Nil while the partner's time zone is hidden or unknown, and then their time does not show.
    let partnerTimeZone: TimeZone?
    /// Shrinks the call to its bubble.
    let minimize: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.callScreenPins.sleepControlsShown) private var controlsPinned
    @AccessibilityPresentation(.controls) private var keepsControls
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 72
    @State private var controlsTapped = false
    /// Counts taps on the controls, so each one starts the wait before they hide again.
    @State private var touches = 0
    @State private var isTimerShown = false
    @State private var showsHint = true

    private static let controlsDelay = Duration.seconds(4)
    private static let hintDelay = Duration.seconds(6)
    /// How much black covers the partner's video, so it lights a dark room little more than the
    /// clock does.
    private static let videoDim = 0.7

    private var showsControls: Bool {
        controlsTapped || keepsControls || controlsPinned
    }

    /// The partner's video shows only while its pictures come. A paused or late one would stand
    /// still, so the screen goes back to black.
    private var showsPartnerVideo: Bool {
        session.partnerCamera == .on && session.partnerVideoAspectRatio != nil && !session.isPartnerVideoStalled
    }

    /// Stronger over the partner's video, which is lighter than black.
    private var ink: Color {
        .paeoniaInkGold.opacity(showsPartnerVideo ? 0.8 : 0.55)
    }

    private var quietInk: Color {
        .paeoniaInkGold.opacity(showsPartnerVideo ? 0.6 : 0.35)
    }

    var body: some View {
        // The tap only shows the buttons, and they stay on screen for anyone who uses VoiceOver or
        // Switch Control.
        // swiftlint:disable:next accessibility_trait_for_button
        ZStack {
            ConcentricRectangle(corners: .concentric, isUniform: true)
                .fill(.black)
                .ignoresSafeArea()
            if session.isPartnerCameraOn {
                partnerVideo
                    .opacity(showsPartnerVideo ? 1 : 0)
                    .accessibilityHidden(!showsPartnerVideo)
            }
            TimelineView(.everyMinute) { context in
                clock(at: context.date)
                    // Black behind the words, which only shows over the partner's video.
                    .background {
                        Ellipse()
                            .fill(.black.opacity(0.5))
                            .padding(-PaeoniaSpacing.space32)
                            .blur(radius: 32)
                    }
                    .offset(Self.drift(at: context.date))
            }
            quietLines
                .opacity(showsControls ? 0 : 1)
                .accessibilityHidden(showsControls)
            controls
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
        }
        .contentShape(.rect)
        .onTapGesture { controlsTapped.toggle() }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsControls)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsHint)
        .task(id: ControlsTimer(isShown: controlsTapped, touches: touches, isChoosing: isTimerShown)) {
            guard controlsTapped, !isTimerShown else { return }
            try? await Task.sleep(for: Self.controlsDelay)
            guard !Task.isCancelled else { return }
            controlsTapped = false
        }
        .task {
            try? await Task.sleep(for: Self.hintDelay)
            showsHint = false
        }
        .confirmationDialog(Text(.callsSleepTimerTitle), isPresented: $isTimerShown, titleVisibility: .visible) {
            ForEach(CallSleepTimer.allCases, id: \.self) { timer in
                Button {
                    engine.setSleepTimer(timer)
                } label: {
                    Text(timer.title)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calls.sleep.screen")
    }

    /// Any change to these starts the wait over. The controls stay while the timer's choice is up.
    private struct ControlsTimer: Equatable {
        let isShown: Bool
        let touches: Int
        let isChoosing: Bool
    }

    /// A few points to another place each minute, so the clock never rests on the same pixels.
    static func drift(at date: Date) -> CGSize {
        let minute = max(0, Int(date.timeIntervalSince1970 / 60))
        let steps: [CGFloat] = [-8, -4, 0, 4, 8]
        return CGSize(width: steps[minute % 5], height: steps[(minute / 5) % 5] * 3)
    }

    // MARK: - The partner's video

    /// The partner's camera behind the clock. It fills the screen or shows whole by the call
    /// screen's rule for a big camera.
    private var partnerVideo: some View {
        GeometryReader { proxy in
            let size = CallStageLayout.camera(session.partnerVideoAspectRatio, on: proxy.size)
            CallVideoView(engine: engine, source: .partner)
                .frame(width: size.width, height: size.height)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay { Color.black.opacity(Self.videoDim) }
        .clipShape(ConcentricRectangle(corners: .concentric, isUniform: true))
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel(CallVideoSource.partner.accessibilityLabel(partnerName: partnerName))
        .accessibilityIdentifier("calls.sleep.video.partner")
    }

    // MARK: - The clock

    private func clock(at date: Date) -> some View {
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
                partnerLine(at: date)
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
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, PaeoniaSpacing.space32)
        .accessibilityElement(children: .combine)
    }

    /// What the microphones and cameras do that a person in the dark cannot see: the partner's
    /// camera paused, such as when their phone locked, this person's microphone off, and this
    /// person's camera on.
    @ViewBuilder private var deviceLines: some View {
        if session.partnerCamera == .paused {
            Text(.callsPartnerCameraPaused(partnerName))
        }
        if session.isMuted {
            Label {
                Text(.callsSleepMuted)
            } icon: {
                Image(systemName: "mic.slash.fill")
            }
        }
        if session.isCameraOn {
            Label {
                Text(.callsSleepCameraOn)
            } icon: {
                Image(systemName: "video.fill")
            }
        }
    }

    @ViewBuilder
    private func partnerLine(at date: Date) -> some View {
        if let partnerTimeZone {
            let time = CallNightCheck.localTime(at: date, in: partnerTimeZone)
            Text(.callsSleepPartnerTime(partnerName, time))
                .accessibilityLabel(Text(.callsPartnerTime(time, partnerName)))
        } else {
            Text(verbatim: partnerName)
        }
    }

    /// What the partner just did with sleep mode, and how to reach the buttons, at the bottom while
    /// the buttons are hidden.
    private var quietLines: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Spacer(minLength: 0)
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
        .foregroundStyle(quietInk)
        .multilineTextAlignment(.center)
        .padding(.horizontal, PaeoniaSpacing.space32)
        .padding(.bottom, PaeoniaSpacing.space32)
        .allowsHitTesting(false)
    }

    // MARK: - The buttons

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Button(action: minimize) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .accessibilityLabel(Text(.callsMinimize))
                .accessibilityIdentifier("calls.sleep.minimize")
                Spacer(minLength: 0)
                if session.isCameraOn {
                    ownCamera
                        .transition(.opacity)
                }
            }
            .padding(.top, PaeoniaSpacing.space8)
            Spacer(minLength: 0)
            buttons
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                .simultaneousGesture(TapGesture().onEnded { touches += 1 })
        }
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.bottom, PaeoniaSpacing.space24)
    }

    /// What this person's camera sends, with the buttons, so they can see it and flip it before
    /// they sleep. It hides with them, because it would light the room.
    private var ownCamera: some View {
        let size = CallVideoSource.local.previewSize(in: session, sideways: false)
        return CallVideoView(engine: engine, source: .local)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomTrailing) {
                CallFlipButton { engine.flipCamera() }
            }
            .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
            .simultaneousGesture(TapGesture().onEnded { touches += 1 })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CallVideoSource.local.accessibilityLabel(partnerName: partnerName))
            .accessibilityActions {
                Button { engine.flipCamera() } label: { Text(.callsFlipCamera) }
            }
            .accessibilityIdentifier("calls.sleep.video.local")
    }

    private var buttons: some View {
        HStack(alignment: .top, spacing: 0) {
            CallControlButton(
                systemImage: session.isMuted ? "mic.slash.fill" : "mic.fill",
                title: .callsControlMute, isOn: session.isMuted, identifier: "calls.sleep.mute"
            ) { engine.setMuted(!session.isMuted) }

            CallControlButton(
                systemImage: session.isCameraOn ? "video.fill" : "video.slash.fill",
                title: .callsControlCamera, isOn: session.isCameraOn, identifier: "calls.sleep.camera"
            ) { engine.setCameraOn(!session.isCameraOn) }

            CallControlButton(
                systemImage: "timer", title: .callsSleepTimer, isOn: session.sleep.endsAt != nil,
                identifier: "calls.sleep.timer"
            ) { isTimerShown = true }

            CallControlButton(
                systemImage: "sun.max.fill", title: .callsSleepWakeUp, identifier: "calls.sleep.wakeUp"
            ) { engine.setSleepMode(false) }
            .accessibilityHint(Text(.callsSleepWakeUpHint))

            CallControlButton(
                systemImage: "phone.down.fill", title: .callsControlEnd, fill: .paeoniaError,
                identifier: "calls.sleep.end"
            ) { engine.end() }
        }
    }
}

extension View {
    /// Covers the call screen with `CallSleepScreen` while the call is in sleep mode and under
    /// way. The cover moves with the call screen, so the swipe down still shrinks the call, and
    /// VoiceOver reads only the cover.
    func callSleepScreen(
        session: CallSession, engine: any CallEngineActions, partnerName: String, partnerTimeZone: TimeZone?,
        minimize: @escaping () -> Void
    ) -> some View {
        let isSleeping = switch session.phase {
        case .active, .reconnecting: session.sleep.isOn
        default: false
        }
        return accessibilityHidden(isSleeping)
            .overlay {
                if isSleeping {
                    CallSleepScreen(
                        session: session, engine: engine, partnerName: partnerName,
                        partnerTimeZone: partnerTimeZone, minimize: minimize)
                        .transition(.opacity)
                }
            }
    }
}

extension CallSleepNotice {
    /// "Robin turned on sleep mode" or "Robin turned off sleep mode".
    func text(partnerName: String) -> LocalizedStringResource {
        switch self {
        case .partnerTurnedOn: .callsSleepPartnerTurnedOn(partnerName)
        case .partnerTurnedOff: .callsSleepPartnerTurnedOff(partnerName)
        }
    }
}

private extension CallSleepTimer {
    var title: LocalizedStringResource {
        switch self {
        case .off: .callsSleepTimerOff
        case .halfHour: .callsSleepTimerHalfHour
        case .hour: .callsSleepTimerHour
        case .twoHours: .callsSleepTimerTwoHours
        }
    }
}
