import OSLog
import Observation
import SwiftUI
import UIKit

extension View {
    /// Mounts the call screen, the bubble and the ring pill once for the signed-in app, in a window
    /// of their own above every screen, sheet and cover, and puts the `CallStarter` for the phone
    /// buttons in the environment. While no call is up the window shows the partner's avatar, while
    /// `presence` says the partner is here. It also takes the call start request that waits
    /// (`CallStartRequests`), and cancels one under way when `coupleID` changes. Does nothing
    /// without a `CallCenter` in the environment.
    func callOverlay(
        participants: DailyChallengeParticipants, presence: PartnerPresenceModel, coupleID: UUID?,
        deepLink: Binding<CallDeepLink?> = .constant(nil)
    ) -> some View {
        modifier(CallOverlayMount(
            participants: participants, presence: presence, coupleID: coupleID, deepLink: deepLink))
    }

    /// Where the bubble must stay above, in global coordinates, such as the top of the game chat
    /// panel. The bubble also stays above the bottom controls that `paeoniaBannerBottomEdge` reports,
    /// such as a chat's composer.
    func callBubbleBottomEdge(_ edge: CGFloat?) -> some View {
        preference(key: CallBubbleBottomEdgeKey.self, value: edge)
    }
}

extension EnvironmentValues {
    /// The full call screen covers the whole app (`CallOverlayModel.coversApp`), so what animates
    /// on the app's screens can stop until it leaves.
    @Entry var callScreenCoversApp = false
    /// Read at the point of use, so dragging the call does not relayout the whole app.
    @Entry var callBubbleSource: CallOverlayModel?
}

#if DEBUG
extension EnvironmentValues {
    /// A developer scenario's marker for scripts, drawn in the call's window.
    @Entry var callOverlayDeveloperMarker: AnyView?
}
#endif

struct CallBubbleBottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

private struct CallOverlayMount: ViewModifier {
    let participants: DailyChallengeParticipants
    let presence: PartnerPresenceModel
    let coupleID: UUID?
    @Binding var deepLink: CallDeepLink?

    @Environment(CallCenter.self) private var center: CallCenter?
    /// A developer scenario brings its own, with the night question already up.
    @Environment(CallStarter.self) private var injectedStarter: CallStarter?

    func body(content: Content) -> some View {
        if let center {
            content.modifier(CallOverlayHost(
                center: center, starter: injectedStarter, participants: participants, presence: presence,
                coupleID: coupleID, deepLink: $deepLink))
        } else {
            content
        }
    }
}

private struct CallOverlayHost: ViewModifier {
    let center: CallCenter
    let participants: DailyChallengeParticipants
    let coupleID: UUID?
    @Binding var deepLink: CallDeepLink?

    @State private var starter: CallStarter
    @State private var model: CallOverlayModel
    @State private var window = CallOverlayWindowController()
    @Environment(\.profilePhotoImageProvider) private var photoProvider
    @Environment(\.avatarStyling) private var avatarStyling
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.callTurnOverride) private var turnOverride
    @Environment(\.callScreenPins) private var pins
    @Environment(\.callInitialPresentation) private var initialPresentation
    @Environment(\.callFollowUpPreview) private var followUpPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.launchIntroComplete) private var launchIntroComplete
    @Environment(PartnerStatusModel.self) private var partnerStatus: PartnerStatusModel?
    #if DEBUG
    @Environment(\.callOverlayDeveloperMarker) private var developerMarker
    #endif

    init(
        center: CallCenter, starter: CallStarter?, participants: DailyChallengeParticipants,
        presence: PartnerPresenceModel, coupleID: UUID?, deepLink: Binding<CallDeepLink?>
    ) {
        self.center = center
        self.participants = participants
        self.coupleID = coupleID
        _deepLink = deepLink
        _starter = State(initialValue: starter ?? CallStarter(center: center))
        _model = State(initialValue: CallOverlayModel(
            center: center, participants: participants, presence: presence))
    }

    func body(content: Content) -> some View {
        showingThePartnerInPictureInPicture(takingStartRequests(followingTheCall(content)))
            .environment(\.callScreenCoversApp, model.coversApp)
            .environment(\.callBubbleSource, model)
            .environment(\.coupleChatWindowAbove, model.chatWindowAbove(window.uiWindow))
            .environment(starter)
            .callNightCheck(starter)
            .callBusyCheck(starter)
            .talkPrompts(starter, partnerName: participants.partnerName)
            .onPreferenceChange(PaeoniaBannerBottomEdgeKey.self) { model.controlsTop = $0 }
            .onPreferenceChange(CallBubbleBottomEdgeKey.self) { model.panelTop = $0 }
            .onChange(of: participants) { _, participants in model.participants = participants }
            .onChange(of: account, initial: true) { _, account in model.account = account }
            .onChange(of: followUpPreview, initial: true) { _, preview in model.followUp.preview = preview }
            .onDockedKeyboardChange { model.keyboardIsUp = $0 }
            .onChange(of: model.callCover, initial: true) { _, cover in model.presence.callCover = cover }
            .onChange(of: model.layer, initial: true) { _, layer in window.show(layer) }
            .onChange(of: scenePhase) { _, phase in refreshGameTurns(onReturnTo: phase) }
            .onAppear {
                model.followCalls()
                starter.overlay = model
                starter.partnerTalkStatus = { [partnerStatus] in partnerStatus?.reading?.partnerTalkStatus }
                if initialPresentation == .small { model.minimize() }
                let root = CallOverlayRoot(model: model)
                    .environment(starter)
                    .environment(partnerStatus)
                    .environment(\.profilePhotoImageProvider, photoProvider)
                    .environment(\.avatarStyling, avatarStyling)
                    .environment(\.callScreenPins, pins)
                    #if DEBUG
                    // A window of its own does not get the app window's fixture.
                    .modifier(DeveloperAssistiveTechnologyEnvironment())
                    .overlay(alignment: .topLeading) { developerMarker }
                    #endif
                window.install(root, model: model)
                window.show(model.layer)
            }
            .onDisappear {
                window.remove()
                starter.cancelRequest()
                model.stopFollowingCalls()
            }
            .task { await center.engine.followCallContext() }
    }

    /// Picture in Picture shows where the partner is and what they do there. Its button back to the
    /// app returns to what was on screen, and opens only what the partner opened from Together, or the
    /// game where it is this person's turn, while the window says it, with the call in its bubble. It
    /// shows in the background, where no view draws, so it hears the partner from the model and not from
    /// a view's change.
    private func showingThePartnerInPictureInPicture(_ content: some View) -> some View {
        content
            .task {
                for await presence in Observations({ [model] in model.presence.pictureInPicture }) {
                    center.engine.setPictureInPicturePresence(presence)
                }
            }
            .onAppear {
                // The person tapped back to the call, so anything else would close what they had
                // open. Only a callout that asks them to come is opened.
                center.returnedFromPictureInPicture = { [model] callout in
                    switch callout {
                    case let .together(notice): model.openTogether(notice)
                    case let .game(kind, .yourTurn): model.openPartnerPlace(.game(kind))
                    default: break
                    }
                }
            }
            .onDisappear { center.returnedFromPictureInPicture = nil }
    }

    /// The call screen says whose turn it is from the games feeds, which run outside the Games tab
    /// only after a game push in the foreground. A move made while the app was in the background
    /// pushed while no feed listened.
    private func refreshGameTurns(onReturnTo phase: ScenePhase) {
        if phase == .active, model.callLayer != nil {
            LiveFeedDemand.shared.touch([.gameTurns])
        }
    }

    /// Who sends from the call's screens, once the app knows the person and the couple.
    private var account: CallFollowUp.Account? {
        guard let userID = participants.currentUserID, let coupleID else { return nil }
        return CallFollowUp.Account(userID: userID, coupleID: coupleID)
    }

    /// Whether a start request waits, and whether the app can take it: in front, unlocked and past
    /// the launch intro.
    private struct StartRequestGate: Equatable {
        let waitingID: UUID?
        let isOpen: Bool
    }

    /// Takes the start request that waits once the app is in front, unlocked and past its launch
    /// intro, which starts the request's 30 seconds. The app lock's cover and the intro sit over
    /// this view, so a request taken sooner would ask its questions behind them. This view shows
    /// only for a signed-in couple with access, so the request is also paired by then. The sheets
    /// and covers over the app close first, as for Call on the partner's avatar, because the night
    /// question is an alert under them. A sheet that must stay open, such as one with unsaved work,
    /// keeps them all open, and the request then waits, within its deadline, for the person to close
    /// it, instead of calling behind it or doing nothing. Going to the background and a change of
    /// couple cancel a request under way, with any night question it shows.
    private func takingStartRequests(_ content: some View) -> some View {
        content
            .onChange(
                of: StartRequestGate(
                    waitingID: CallStartRequests.shared.waiting?.id,
                    isOpen: scenePhase == .active && launchIntroComplete && !AppLockModel.shared.isCovering),
                initial: true
            ) { _, gate in
                guard gate.isOpen, let request = CallStartRequests.shared.take() else { return }
                starter.hold(request)
                let closes = startOnceCoversClose(request)
                let source = String(describing: request.source)
                CallStartRequests.log.notice(
                    "start request taken: source=\(source, privacy: .public), sheets closed=\(closes)")
            }
            .onChange(
                of: StartRequestGate(
                    waitingID: deepLink?.id,
                    isOpen: launchIntroComplete && !AppLockModel.shared.isCovering),
                initial: true
            ) { _, gate in
                guard gate.isOpen, let link = deepLink else { return }
                deepLink = nil
                model.askToCall(video: link.video)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in model.scenePhase = phase }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .background else { return }
                starter.cancelRequest()
                model.followUp.appLeftForeground()
            }
            // The couple's id arriving after launch is no change of couple.
            .onChange(of: coupleID) { old, _ in
                if old != nil {
                    starter.cancelRequest()
                    model.dismissReadyToCall()
                }
            }
    }

    /// Closes the sheets over the app and starts `request`. A sheet with unsaved work stays open, so
    /// the request waits for the person to close it, until its deadline. Returns whether the sheets
    /// closed at once.
    private func startOnceCoversClose(_ request: CallStartRequest) -> Bool {
        let start: @MainActor @Sendable () -> Void = { [starter, partnerName = participants.partnerName] in
            Task { await starter.start(request, partnerName: partnerName) }
        }
        guard !AppCovers.close(then: start) else { return true }
        let closed = NotificationCenter.default.notifications(named: PaeoniaAppWindow.coverDidClose).map { _ in }
        let waiting = Task { [starter] in
            for await _ in closed {
                guard starter.holds(request) else { return }
                if AppCovers.close(then: start) { return }
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(max(0, (request.deadline ?? .now).timeIntervalSinceNow)))
            waiting.cancel()
        }
        return false
    }

    /// Gives the partner's shared screen the big spot, says whether "Just us" can open, and tells the
    /// cameras how big they show here. That goes on in the background too, where no
    /// view draws, so it hears the model and not a view's change.
    private func followingTheCall(_ content: Content) -> some View {
        content
            .task {
                for await shown in Observations({ [model] in model.camerasShown }) {
                    center.engine.setCamerasShown(shown)
                }
            }
            // The partner shares their screen to show it, so it fills the call screen.
            .onChange(of: center.session?.isPartnerSharingScreen == true) { _, isSharing in
                guard isSharing else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { model.stageOrder.showPartnerScreen() }
            }
            // Talking on a live call with the partner clears any forgotten busy status automatically.
            .onChange(of: center.session?.phase.isUnderWay == true) { _, isUnderWay in
                guard isUnderWay, let partnerStatus,
                      partnerStatus.reading?.ownTalkStatus.isBusy(at: .now) == true
                else { return }
                Task { await partnerStatus.setBusy(nil) }
            }
            .onChange(of: chatContext.isAvailable, initial: true) { _, available in model.canOpenChat = available }
            .onChange(of: turnOverride, initial: true) { _, turn in model.turnOverride = turn }
    }
}

/// The call screen, the bubble, the ring pill or the partner's avatar, in the overlay window.
private struct CallOverlayRoot: View {
    let model: CallOverlayModel

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var morph

    var body: some View {
        GeometryReader { proxy in
            layers(screenTravel: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom)
        }
        .environment(\.callMorph, morph)
        .environment(\.scenePhase, model.scenePhase)
        .animation(reduceMotion ? nil : PaeoniaMotion.callOverlay, value: model.shownLayer)
        .preferredColorScheme(.dark)
        .callAnnouncements(model)
        // The window's layer stays the same, so VoiceOver hears of the call's callout only from here.
        .onChange(of: model.presence.callCallout) { _, callout in
            guard let callout else { return }
            AccessibilityNotification.Announcement(
                callout.accessibilityLabel(partnerName: model.participants.partnerName)
            ).post()
        }
        .onChange(of: model.presence.callTogether) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(
                PresenceCallout.together(notice).accessibilityLabel(partnerName: model.participants.partnerName)
            ).post()
        }
        .onChange(of: model.center.session?.weakConnection) { _, side in
            guard let side else { return }
            AccessibilityNotification.Announcement(side == .mine
                ? String(localized: .callsWeakConnectionMine)
                : String(localized: .callsWeakConnectionPartner)).post()
        }
        .onChange(of: model.center.session?.videoPausedFor) { _, side in
            guard let side else { return }
            AccessibilityNotification.Announcement(side == .mine
                ? String(localized: .callsWeakConnectionVideoPaused)
                : String(localized: .callsWeakConnectionVideoPausedPartner)).post()
        }
        .onChange(of: model.shownLayer == .rejoin) { _, isShown in
            guard isShown else { return }
            AccessibilityNotification.Announcement(
                String(localized: .callsRejoinAccessibilityLabel(model.participants.partnerName))
            ).post()
        }
        .onChange(of: model.center.session?.partnerHearts ?? 0) { old, new in
            guard new > old else { return }
            AccessibilityNotification.Announcement(
                String(localized: .callsHeartReceived(model.participants.partnerName))).post()
        }
        .onChange(of: model.center.session?.sleepNotice) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(
                String(localized: notice.text(partnerName: model.participants.partnerName))).post()
        }
        .onChange(of: model.center.session?.shareNotice) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(
                String(localized: notice.text(partnerName: model.participants.partnerName))).post()
        }
        // The full call screen follows how the phone is held, like the Camera app.
        .onChange(of: model.shownLayer == .screen && model.center.session != nil, initial: true) { _, isScreen in
            CallHoldSensor.shared.setUsed(isScreen, by: .callScreen)
        }
    }

    /// `screenTravel` is the window's whole height. The call screen's background reaches under
    /// the home indicator, so sliding it by its own height would leave a strip on screen.
    private func layers(screenTravel: CGFloat) -> some View {
        ZStack {
            switch model.shownLayer {
            case .presence:
                PresencePillLayer(overlay: model)
                    .transition(.opacity)
            case .screen:
                screenLayer(screenTravel: screenTravel)
            case .bubble, .ring:
                if let session = model.center.session ?? model.lastSession {
                    callLayer(session, screenTravel: screenTravel)
                }
            case .rejoin:
                CallRejoinLayer(model: model)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            case .hidden:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A photo taps on both phones, whether the call fills the screen or is small.
        .onChange(of: model.center.session?.photoFlashes ?? 0) { previous, flashes in
            if flashes > previous { PaeoniaHaptics.photoTaken() }
        }
    }

    @ViewBuilder
    private func screenLayer(screenTravel: CGFloat) -> some View {
        if let session = model.center.session, !session.isEnded {
            callLayer(session, screenTravel: screenTravel)
        } else if let ready = model.readyToCall {
            readyLayer(ready, screenTravel: screenTravel)
        } else if let session = model.center.session ?? model.lastSession {
            callLayer(session, screenTravel: screenTravel)
        }
    }

    private func readyLayer(_ prompt: CallReadyPrompt, screenTravel: CGFloat) -> some View {
        CallReadyScreen(
            center: model.center, prompt: prompt, participants: model.participants,
            placePill: model.presence.callPill,
            openPlace: { place in
                model.dismissReadyToCall()
                model.openPartnerPlace(place)
            },
            startCall: { startReadyCall(prompt) },
            dismiss: model.dismissReadyToCall
        )
        .transition(.asymmetric(
            insertion: arrives(from: .presence) ? .opacity : .offset(y: screenTravel),
            removal: reduceMotion || model.presence.isShown ? .opacity : .offset(y: screenTravel)
        ))
    }

    private func startReadyCall(_ prompt: CallReadyPrompt) {
        let partnerName = model.participants.partnerName
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
            model.dismissReadyToCall()
        }
        AppCovers.close { [starter] in
            starter?.start(partnerName: partnerName, video: prompt.video)
        }
    }

    @ViewBuilder
    private func callLayer(_ session: CallSession, screenTravel: CGFloat) -> some View {
        // While the call rings inside the app, the pill and the call screen morph into each other:
        // the one leaving fades while their shared parts (`CallMorphPart`) move. The partner's
        // avatar's photo grows into either, and an ended call shrinks back into it. A view that
        // leaves keeps the transition of its last update, so the leaving side reads the ring or
        // the call's end, and the arriving side reads the layer it replaces.
        let leavesByMorph = reduceMotion || (session.ringsInApp && session.phase == .ringing)
            || model.endsIntoPresence(session)
        switch model.shownLayer {
        case .screen:
            CallScreen(
                center: model.center, session: session, participants: model.participants,
                callout: model.presence.callCallout, together: model.presence.callTogether,
                openCallout: model.openCallout, openTogether: model.openTogether,
                dismissTogether: model.presence.clearCallTogether,
                placePill: model.presence.callPill, openPlace: model.openPartnerPlace,
                minimize: model.minimize,
                stageOrder: Bindable(model).stageOrder, thrownCorner: Bindable(model).previewCorner,
                canOpenChat: model.canOpenChat, deviceTurn: model.turn,
                turnChoice: CallHoldSensor.shared.choice, toggleTurn: CallHoldSensor.shared.toggleTurn,
                followUp: model.followUp, callAgain: { model.callAgain(with: starter) },
                declineWithReply: model.declineWithReply,
                setWritingReply: model.setWritingReply)
                .transition(.asymmetric(
                    insertion: arrives(from: .ring) || arrives(from: .presence) ? .opacity : .offset(y: screenTravel),
                    removal: leavesByMorph ? .opacity : .offset(y: screenTravel)
                ))
        case .bubble:
            CallBubbleLayer(model: model, session: session)
                .transition(reduceMotion ? .opacity : .paeoniaPop)
        case .ring:
            // A pill at the avatar never travels in from the top edge.
            let slide: AnyTransition = model.ringAnchor == .top
                ? .move(edge: .top).combined(with: .opacity) : .opacity
            CallRingLayer(model: model, session: session)
                .transition(.asymmetric(
                    insertion: arrives(from: .screen) || arrives(from: .presence) ? .opacity : slide,
                    removal: leavesByMorph ? .opacity : slide
                ))
        case .rejoin, .presence, .hidden:
            EmptyView()
        }
    }

    private func arrives(from layer: CallOverlayModel.Layer) -> Bool {
        reduceMotion || model.previousShownLayer == layer
    }
}
