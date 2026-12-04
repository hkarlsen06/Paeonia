import AVFoundation
import SwiftUI

/// The call screen in sleep mode, over the full call screen while the call is under way. True
/// black, with this phone's time, the partner's name and their time while their time zone is known,
/// and when the call ends by itself, all in a dim warm color that barely lights a dark room. While
/// the partner's camera sends, their video shows under black at `videoDim`, and the clock sits in
/// the black beside it when it fits there. A tap shows Mute, Camera, Timer, Wake up and End for 4
/// seconds, with the chevron that shrinks the call and, while this person's camera is on, what it
/// sends. Wake up shows the call on this phone only, and the partner's phone stays asleep. Someone
/// who uses VoiceOver, Switch Control or the Extra controls setting keeps them on screen. The clock
/// moves to another place each minute (`CallSleepClockPlace`), for a screen that stays on all night:
/// this screen keeps it awake while it shows, and the person can lock the phone themselves. The app
/// never changes the screen's brightness, because that change would outlive the call until the phone
/// locks. While Voice Isolation is on, which could cut the breathing a partner wants to hear, the
/// buttons show at first with one that opens the system's microphone modes, since no app can change
/// the mode itself.
struct CallSleepScreen: View {
    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    /// Nil while the partner's time zone is hidden or unknown, and then their time does not show.
    let partnerTimeZone: TimeZone?
    /// Shrinks the call to its bubble.
    let minimize: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.callScreenPins.sleepControlsShown) private var controlsPinned
    @AccessibilityPresentation(.controls) private var keepsControls
    @State private var controlsTapped = false
    /// Counts taps on the controls, so each one starts the wait before they hide again.
    @State private var touches = 0
    @State private var isTimerShown = false
    @State private var showsHint = true
    @State private var isVoiceIsolated = false
    /// The clock with its margin, as it last measured.
    @State private var clockFrame = CGSize.zero
    /// Where the chevron's row ends and the buttons start, in `Self.space`. While the buttons stay
    /// on screen the clock moves only between them.
    @State private var controlsTop = CGFloat.zero
    @State private var controlsBottom = CGFloat.infinity

    private static let controlsDelay = Duration.seconds(4)
    private static let hintDelay = Duration.seconds(6)
    /// How much black covers the partner's video, so it lights a dark room little more than the
    /// clock does.
    private static let videoDim = 0.7
    nonisolated private static let space = "callSleepScreen"

    private var showsControls: Bool {
        controlsTapped || keepsControls || controlsPinned
    }

    /// The partner's video shows only while its pictures come. A paused or late one would stand
    /// still, so the screen goes back to black.
    private var showsPartnerVideo: Bool {
        let picture = session.partnerMainPicture
        return session.partnerMainCamera == .on && picture.aspectRatio != nil && !picture.isStalled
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
            placedClock
            controls
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
        }
        .coordinateSpace(.named(Self.space))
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
        .onAppear {
            followMicrophoneMode()
            if isVoiceIsolated { controlsTapped = true }
        }
        // The person comes back from the system's microphone modes, or from anywhere they changed it.
        .onChange(of: scenePhase) { _, phase in if phase == .active { followMicrophoneMode() } }
        .onChange(of: showsControls) { followMicrophoneMode() }
        .keepsScreenAwake()
        .confirmationDialog(Text(.callsSleepTimerTitle), isPresented: $isTimerShown, titleVisibility: .visible) {
            ForEach(CallSleepTimer.allCases, id: \.self) { timer in
                Button {
                    engine.setSleepTimer(timer)
                } label: {
                    Text(timer.title)
                }
            }
        } message: {
            if let endsAt = session.sleep.endsAt {
                Text(.callsSleepEndsAt(endsAt.formatted(date: .omitted, time: .shortened)))
            } else {
                Text(.callsSleepTimerNone)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calls.sleep.screen")
    }

    private func followMicrophoneMode() {
        isVoiceIsolated = AVCaptureDevice.activeMicrophoneMode == .voiceIsolation
    }

    /// Any change to these starts the wait over. The controls stay while the timer's choice is up.
    private struct ControlsTimer: Equatable {
        let isShown: Bool
        let touches: Int
        let isChoosing: Bool
    }

    // MARK: - The partner's video

    /// The partner's camera behind the clock. It fills the screen or shows whole by the call
    /// screen's rule for a big camera.
    private var partnerVideo: some View {
        GeometryReader { proxy in
            let size = CallStageLayout.camera(.partner(session.partnerMainLane), in: session, on: proxy.size)
            CallVideoView(engine: engine, source: .partner)
                .frame(width: size.width, height: size.height)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .modifier(CallPartnerFramingReport(
                    engine: engine, callID: session.id, surface: .sleep,
                    framing: CallCameraFraming(lane: session.partnerMainLane, size: size)))
        }
        .overlay { Color.black.opacity(Self.videoDim) }
        .clipShape(ConcentricRectangle(corners: .concentric, isUniform: true))
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel(CallVideoSource.partner.accessibilityLabel(partnerName: partnerName))
        .accessibilityIdentifier("calls.sleep.video.partner")
    }

    /// Where the partner's video shows on a screen of `size`, the same frame `partnerVideo` gives it.
    private func videoFrame(on size: CGSize) -> CGRect? {
        guard showsPartnerVideo else { return nil }
        let video = CallStageLayout.camera(.partner(session.partnerMainLane), in: session, on: size)
        return CGRect(
            x: (size.width - video.width) / 2, y: (size.height - video.height) / 2,
            width: video.width, height: video.height)
    }

    // MARK: - The clock

    /// The clock where `CallSleepClockPlace` puts it this minute. It is as wide as the widest
    /// band beside the video at most, so its lines wrap to fit there.
    private var placedClock: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            // A button that stays on screen keeps the clock off it. One a tap showed covers it for
            // a few seconds, which is better than a clock that jumps away and back.
            let origin = proxy.frame(in: .named(Self.space)).origin
            let top = keepsControls || controlsPinned ? max(insets.top, controlsTop - origin.y) : insets.top
            let bottom = keepsControls || controlsPinned
                ? min(proxy.size.height - insets.bottom, controlsBottom - origin.y)
                : proxy.size.height - insets.bottom
            let safe = CGRect(
                x: insets.leading, y: top,
                width: proxy.size.width - insets.leading - insets.trailing, height: max(0, bottom - top))
            let video = videoFrame(on: proxy.size)
            let widest = CallSleepClockPlace.rooms(beside: video, in: safe).map(\.width).max() ?? safe.width
            TimelineView(.everyMinute) { context in
                let place = CallSleepClockPlace(at: context.date, clock: clockFrame, safe: safe, video: video)
                CallSleepClock(
                    session: session, partnerName: partnerName, partnerTimeZone: partnerTimeZone,
                    date: context.date, isOverVideo: place.isOverVideo, showsHint: showsHint,
                    showsControls: showsControls, isVoiceIsolated: isVoiceIsolated)
                    .padding(.horizontal, PaeoniaSpacing.space24)
                    .padding(.vertical, PaeoniaSpacing.space16)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { clockFrame = $0 }
                    .frame(maxWidth: max(widest, safe.width / 2))
                    .position(place.center)
            }
        }
        .ignoresSafeArea()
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
                if session.camera.isOn {
                    ownCamera
                        .transition(.opacity)
                }
            }
            .padding(.top, PaeoniaSpacing.space8)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: {
                controlsTop = $0
            }
            Spacer(minLength: 0)
            if isVoiceIsolated {
                voiceIsolationButton
                    .padding(.bottom, PaeoniaSpacing.space16)
            }
            buttons
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                .simultaneousGesture(TapGesture().onEnded { touches += 1 })
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minY } action: {
                    controlsBottom = $0
                }
        }
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.bottom, PaeoniaSpacing.space24)
    }

    /// What this person's camera sends, with the buttons, so they can see it and flip it before
    /// they sleep. It hides with them, because it would light the room.
    private var ownCamera: some View {
        let size = CallVideoSource.local.previewSize(in: session, sideways: false)
        return CallStageVideoView(engine: engine, video: .local(session.shownLocalCameras.main), mirrorsCamera: false)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomTrailing) {
                CallFlipButton(hint: session.flipHint) { engine.flipCamera() }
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

    /// No app can change the microphone's mode, so this opens the system's choice of modes.
    private var voiceIsolationButton: some View {
        Button {
            AVCaptureDevice.showSystemUserInterface(.microphoneModes)
        } label: {
            Text(.callsSleepVoiceIsolationOff)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .accessibilityHint(Text(.callsSleepVoiceIsolationOffHint))
        .accessibilityIdentifier("calls.sleep.voiceIsolation")
        .simultaneousGesture(TapGesture().onEnded { touches += 1 })
    }

    private var buttons: some View {
        HStack(alignment: .top, spacing: 0) {
            CallControlButton(
                systemImage: session.isMuted ? "mic.slash.fill" : "mic.fill",
                title: .callsControlMute, isOn: session.isMuted, identifier: "calls.sleep.mute"
            ) { engine.setMuted(!session.isMuted) }

            CallControlButton(
                systemImage: session.camera.isOn ? "video.fill" : "video.slash.fill",
                title: .callsControlCamera, isOn: session.camera.isOn, identifier: "calls.sleep.camera"
            ) { engine.setCameraOn(!session.camera.isOn) }

            CallControlButton(
                systemImage: "timer", title: .callsSleepTimer, isOn: session.sleep.endsAt != nil,
                identifier: "calls.sleep.timer"
            ) { isTimerShown = true }

            CallControlButton(
                systemImage: "sun.max.fill", title: .callsSleepWakeUp, identifier: "calls.sleep.wakeUp"
            ) { engine.wakeUpHere() }
            .accessibilityHint(Text(.callsSleepWakeUpHint(partnerName)))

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
        case .active, .reconnecting: session.sleep.isAsleepHere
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
    /// "Robin turned on sleep mode", "Robin set the call to end at 01:30" and the like.
    func text(partnerName: String) -> LocalizedStringResource {
        switch self {
        case .partnerTurnedOn: .callsSleepPartnerTurnedOn(partnerName)
        case .partnerTurnedOff: .callsSleepPartnerTurnedOff(partnerName)
        case let .partnerSetTimer(endsAt):
            .callsSleepPartnerSetTimer(partnerName, endsAt.formatted(date: .omitted, time: .shortened))
        case .partnerRemovedTimer: .callsSleepPartnerRemovedTimer(partnerName)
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
