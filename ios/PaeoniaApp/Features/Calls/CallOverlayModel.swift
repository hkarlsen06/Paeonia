import Observation
import SwiftUI

/// Where the partner's call rings inside the app.
nonisolated enum RingAnchor: Equatable, Sendable {
    /// Under the status bar and the Dynamic Island.
    case top
    /// Grown out of the partner's avatar at its spot.
    case avatar(CallBubbleSpot)
}

/// How the call shows inside the app: the full call screen, or small over the other screens, as the
/// floating bubble or, while the partner's call rings in the app, the ring pill.
nonisolated enum CallPresentation: Equatable, Sendable {
    case full
    case small

    /// What the call shows after `old` became `new`. A new call opens the full call screen, except a
    /// ring inside the app, which starts small as the ring pill. A ring that stops ringing inside the
    /// app, because the person answered it or it went to the system's call UI, opens the full call
    /// screen too, where the call shows once it connects. So does a call that ends with something to
    /// read or do (`CallSession.holdsEndedScreen`), such as Call again after no answer, which only the
    /// full screen offers. Any other change keeps `current`, which the person chose.
    static func after(_ old: CallSession?, _ new: CallSession?, current: Self) -> Self {
        guard let new else { return current }
        if new.id != old?.id { return new.ringsInApp ? .small : .full }
        if old?.ringsInApp == true, !new.ringsInApp { return .full }
        if new.holdsEndedScreen, old?.isEnded == false { return .full }
        return current
    }
}

extension EnvironmentValues {
    /// Starts a developer scenario's call small or full, in place of where a new call starts.
    @Entry var callInitialPresentation: CallPresentation?
}

/// What the overlay window shows, and where the bubble may go. It owns whether the call shows full
/// or small, which follows the call (`CallPresentation.after`) and the person's taps.
@MainActor
@Observable
final class CallOverlayModel {
    enum Layer: Equatable {
        case hidden
        case screen
        case bubble
        /// The partner's call ringing inside the app, as a pill (`ringAnchor`).
        case ring
        /// A call this person is still in after the app closed during it, as a pill at the top
        /// that rejoins it (`CallCenter.callToRejoin`).
        case rejoin
        /// No call, and the partner is here: their avatar at its spot (`PresencePillLayer`).
        case presence
    }

    let center: CallCenter
    let presence: PartnerPresenceModel
    let avatarPhoto = PaeoniaProfilePhotoAvatar.Handoff()
    var participants: DailyChallengeParticipants
    /// The top of the screen's bottom controls (`PaeoniaBannerBottomEdgeKey`), in global coordinates.
    var controlsTop: CGFloat?
    let surroundings = PartnerOverlayScene()
    var avatarNeedsTab = false
    var avatarSpot: CallBubbleSpot?
    var isDocked = false
    var avatarIsInToolbar = false
    /// Where the partner's open card lies across the toolbar, from side to side in global coordinates. Us's own
    /// buttons give way to it (`givesWayToPresenceCard`).
    var toolbarCard: ClosedRange<CGFloat>?
    var portraitDrag: CGSize?
    var avatarLayerFrame = CGRect.zero
    var isOnPlayerPortrait: Bool {
        guard isDocked, shownLayer == .presence else { return false }
        if case .tucked = presence.mode { return false }
        return true
    }
    /// The top of the game chat panel while it is open (`CallBubbleBottomEdgeKey`).
    var panelTop: CGFloat? {
        didSet { if panelTop == nil { endVisit(.gameChat) } }
    }
    /// Where the bubble sits, how much bigger or smaller than `CallBubble.videoSize(for:)` the person
    /// pinched its video, and whether they pushed it into the side of the screen at `spot.edge`, where
    /// it waits as a tab. It comes back out each time the call shrinks to the bubble again.
    var bubble = CallFloat(spot: .initial)
    /// Where the person dragged the bubble or the partner's avatar to. They share it.
    var spot: CallBubbleSpot {
        get { bubble.spot }
        set { bubble.spot = newValue }
    }
    /// The window with the partner's shared screen over the app, placed beside the bubble the first
    /// time it shows during a share. Nil while the partner shares nothing.
    var screenWindow: CallFloat?

    /// The partner's shared screen is on the display, on the call screen or in its window over the app, so a
    /// screenshot shows it.
    private var showsPartnerScreen: Bool {
        switch shownLayer {
        case .screen: true
        case .bubble: screenWindow.map { !$0.showsTab } ?? false
        case .hidden, .ring, .rejoin, .presence: false
        }
    }
    /// Which video fills the call screen. Each call starts over.
    var stageOrder = CallStageOrder()
    /// The corner of the call screen the person dragged the previews to.
    var previewCorner: CallPreviewCorner?
    /// The app has a couple, so "Just us" can open from the call.
    var canOpenChat = false
    /// A developer scenario's pinned turn, in place of how the person holds the phone.
    var turnOverride: CallTurn?
    /// Where the ring pill shows, decided as it comes on screen so it never moves while it rings.
    private(set) var ringAnchor = RingAnchor.top
    /// Where each part is in the window, for `touchArea`. Each has its own, so one that is leaving
    /// can't move another's.
    var bubbleFrame = CGRect.zero
    /// The pill that says where the partner is, the call's news and what the partner just did, beside
    /// the bubble (`CallBubbleLayer`).
    var bubbleNoticesFrame = CGRect.zero
    var screenFrame = CGRect.zero
    var screenTabFrame = CGRect.zero
    var ringFrame = CGRect.zero
    var rejoinFrame = CGRect.zero
    /// The partner's avatar with its pill, notice and toolbar.
    var avatarFrame = CGRect.zero
    var avatarRowFrame = CGRect.zero
    /// The tab at the edge while the avatar or the bubble is tucked away.
    var tabFrame = CGRect.zero
    /// The last call the overlay showed, so the screen, the bubble or the pill can leave on screen
    /// after the engine clears the call.
    private(set) var lastSession: CallSession?
    /// A link or an unrecognized call back waits for the person's tap.
    private(set) var readyToCall: CallReadyPrompt? {
        didSet {
            followCallScreen()
            followCallOverlayVisibility()
        }
    }
    /// The no-answer screen's recorder and the partner's reply.
    let followUp: CallFollowUpModel
    /// Who sends from the call's screens: a voice message after no answer, and the message a
    /// call is declined with. Nil without a couple.
    var account: CallFollowUp.Account? {
        didSet { followUp.account = account }
    }
    /// The person writes their own message to decline with, so the ringing screen stays for it
    /// even after the ring stops.
    fileprivate var isWritingReply = false
    private(set) var presentation: CallPresentation {
        didSet { followCallScreen() }
    }
    /// The layer the window draws. It follows `layer` once the window shows, because a view that
    /// appears in a hidden window skips its transition.
    var shownLayer = Layer.hidden {
        didSet {
            previousShownLayer = oldValue
            if shownLayer != .bubble {
                bubble.isTucked = false
                screenWindow?.isTucked = false
            }
            if shownLayer == .ring, oldValue != .ring { ringAnchor = currentRingAnchor }
            followCallScreen()
        }
    }
    /// Allow the longest overlay transition, including the ring pill’s spring, to settle.
    static let layerSettles = Duration.milliseconds(700)
    /// The call's own full screen has arrived over the whole app and no finger is on it, so nothing
    /// of the app shows. The app's screens stop animating meanwhile (`callScreenCoversApp`), and
    /// the window controller hides them.
    private(set) var coversApp = false {
        didSet { coversAppDidChange?(coversApp) }
    }
    /// Hears `coversApp` change in the same change, before any view draws it.
    @ObservationIgnored var coversAppDidChange: ((Bool) -> Void)?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    /// Waits for the call UI to finish leaving before clearing `CallCenter.isOverlayShowingCall`.
    @ObservationIgnored private var overlayLeaveTask: Task<Void, Never>?
    /// A finger is on the window. On the full screen it may drag the screen down over the app.
    @ObservationIgnored private var isTouched = false
    /// The layer the window drew before, so the call screen and the ring pill can tell a morph
    /// between them from an entrance.
    private(set) var previousShownLayer = Layer.hidden

    init(
        center: CallCenter, participants: DailyChallengeParticipants, presence: PartnerPresenceModel
    ) {
        self.center = center
        self.participants = participants
        self.presence = presence
        followUp = CallFollowUpModel(center: center)
        lastSession = center.session
        presentation = .after(nil, center.session, current: .full)
        surroundings.endVisit = { [weak self] in self?.endVisit($0) }
    }

    /// Follows each change to the call from now on, in the same change, starting with a call that
    /// began between this model's creation and now.
    func followCalls() {
        center.sessionDidChange = { [weak self] old, new in self?.sessionChanged(from: old, to: new) }
        center.showsPartnerScreen = { [weak self] in self?.showsPartnerScreen ?? false }
        if center.session != lastSession { sessionChanged(from: lastSession, to: center.session) }
        followNoAnswer(center.session)
        followCallOverlayVisibility()
    }

    /// Each new call starts over with its videos in their first order.
    private func sessionChanged(from old: CallSession?, to new: CallSession?) {
        followNoAnswer(new)
        defer {
            followCallScreen()
            followCallOverlayVisibility()
        }
        guard let new else { return }
        lastSession = new
        if !new.isEnded { readyToCall = nil }
        if new.id != old?.id { stageOrder = CallStageOrder() }
        presentation = .after(old, new, current: presentation)
        // The ring stopped while the person writes a message to decline with. The screen stays
        // until they send or cancel, so what they typed is not lost.
        if isWritingReply, new.isEnded, old?.isEnded == false {
            center.engine.holdEnded()
        }
    }

    /// Tells the no-answer screen's model when that screen shows and goes. A call that was small
    /// opens full when it ends unanswered (`CallPresentation.after`), so the person keeps what to do next.
    private func followNoAnswer(_ session: CallSession?) {
        guard let session, session.offersFollowUp else {
            followUp.end()
            return
        }
        guard followUp.callID != session.id else { return }
        followUp.partnerUserID = participants.partnerUserID
        followUp.begin(callID: session.id)
    }

    var layer: Layer {
        callLayer ?? (presence.isShown ? .presence : .hidden)
    }

    /// The call's layer, which always wins over the partner's avatar. Nil while no call shows in the
    /// app. An incoming call that rings on the system call UI shows none, and one that rings inside
    /// the app shows as the ring pill until the person opens the full call screen.
    var callLayer: Layer? {
        if let session = center.session, !session.isEnded {
            if session.direction == .incoming, session.phase == .ringing, !session.ringsInApp { return nil }
            guard presentation == .small else { return .screen }
            return session.ringsInApp ? .ring : .bubble
        }
        if readyToCall != nil { return .screen }
        if let session = center.session {
            guard presentation == .small else { return .screen }
            return session.ringsInApp ? .ring : .bubble
        }
        return center.callToRejoin?.wasOnThisDevice == true ? .rejoin : nil
    }

    /// The full call screen says the partner's news only while the call is under way. While it
    /// rings, connects or has ended, the news goes where it goes beside a small call.
    var callCover: PresenceCallCover {
        guard let callLayer else { return .none }
        switch (callLayer, center.session?.phase) {
        case (.screen, .active), (.screen, .reconnecting): return .fullScreen
        default: return .small
        }
    }

    var turn: CallTurn {
        turnOverride ?? CallHoldSensor.shared.turn
    }

    func showFull() {
        presentation = .full
    }

    /// A link or an unrecognized call back can show a live call, but only a tap can start,
    /// answer or rejoin a call or turn on the camera.
    func askToCall(video: Bool) {
        if let session = center.session, !session.isEnded {
            readyToCall = nil
            presentation = .full
            return
        }
        readyToCall = CallReadyPrompt(video: video)
    }

    func dismissReadyToCall() {
        readyToCall = nil
    }

    /// Shrinks the call to its bubble, or to the ring pill while the partner's call rings in the
    /// app. An ended screen that stays, such as no answer, closes instead, since a swipe down is how the
    /// person leaves it.
    func minimize() {
        if center.session?.holdsEndedScreen == true {
            // A recording there stays until its own buttons end it.
            if !followUp.isBusy { center.engine.dismissEnded() }
            return
        }
        presentation = .small
    }

    /// Opens the full call screen from a small window, with that window's video filling it.
    func openFull(showing source: CallVideoSource) {
        if let session = center.session { stageOrder.bringForward(source, in: session) }
        presentation = .full
    }

    /// Opens what the call's callout is about, or "Just us" from the call screen's message button.
    /// The call shrinks to its bubble, so what opens shows under it, and the covers over the app close
    /// first.
    func openCallout(_ destination: PresenceDestination) {
        presentation = .small
        AppCovers.close { [presence] in
            presence.clearCallNotice()
            presence.open(destination)
        }
    }

    /// Opens what the partner opened from Together, and closes its invite.
    func openTogether(_ notice: CallTogetherNotice) {
        presentation = .small
        AppCovers.close { [presence] in
            presence.clearCallTogether()
            presence.open(.link(notice.link))
        }
    }

    /// Opens where the partner is, from the pill under the call's bubble or on the full call screen.
    /// The call shrinks to its bubble, so what opens shows under it, and the covers over the app close
    /// first. The partner on the call screen opens it here too.
    func openPartnerPlace(_ place: AppPlace) {
        guard place != .call else {
            presentation = .full
            return
        }
        presentation = .small
        AppCovers.close { [presence] in presence.open(.place(place)) }
    }

    /// The app's scene phase, which this window's views read as `scenePhase`, because a window of
    /// its own does not get it from the app's scene. UIKit may cancel a finger on the window without a
    /// touch event as the app leaves, so leaving forgets it, or the app would stay uncovered.
    var scenePhase = ScenePhase.active {
        didSet { if scenePhase != .active { windowTouched(false) } }
    }

    /// How big this phone shows each camera. A camera is large only where it fills the full call
    /// screen with the app in front (`CallStageOrder.camerasShown`), on an iPad too, where even a
    /// narrow window shows it several times a preview's size. The bubble, a preview, Picture in
    /// Picture and the app in the background show it small.
    var camerasShown: CallCamerasShown {
        guard scenePhase == .active, callLayer == .screen, let session = center.session else { return .small }
        return stageOrder.camerasShown(in: session)
    }

    /// The keyboard is up. It sits above this window and could cover a ring at the avatar, so a ring
    /// that is already there moves to the top.
    var keyboardIsUp = false {
        didSet { if keyboardIsUp, shownLayer == .ring { ringAnchor = .top } }
    }

    /// The ring grows out of the partner's avatar while it shows at its spot, and else rings at the
    /// top of the screen, as when the avatar is tucked at an edge, the partner is not here, or the
    /// keyboard is up.
    private var currentRingAnchor: RingAnchor {
        guard presence.isShown, !keyboardIsUp else { return .top }
        if case .tucked = presence.mode { return .top }
        return avatarNeedsTab ? .top : .avatar(avatarSpot ?? spot)
    }

    /// The partner's avatar comes back once the call has gone, so an ended call's screen or ring pill
    /// shrinks into it.
    func endsIntoPresence(_ session: CallSession) -> Bool {
        guard case .ended = session.phase else { return false }
        return presence.isShown
    }
}

extension CallOverlayModel {
    /// Where the window takes touches. Everywhere else they reach the app underneath.
    enum TouchArea: Equatable {
        case none
        case everywhere
        case frames([CGRect])

        static func frame(_ frame: CGRect) -> Self {
            .frames([frame])
        }

        func contains(_ point: CGPoint) -> Bool {
            switch self {
            case .none: false
            case .everywhere: true
            case let .frames(frames): frames.contains { $0.contains(point) }
            }
        }
    }

    /// The part the window draws takes the touches. While the avatar's toolbar is open the window
    /// takes every touch, so a tap outside the toolbar closes it and goes no further.
    var touchArea: TouchArea {
        switch shownLayer {
        case .hidden: .none
        case .screen: .everywhere
        case .bubble:
            .frames(smallCallFrames)
        case .ring: .frame(ringFrame)
        case .rejoin: .frame(rejoinFrame)
        case .presence:
            switch presence.mode {
            case .avatar: avatarNeedsTab ? .frame(tabFrame) : avatarTouchArea
            case .expanded: .everywhere
            case .tucked: .frame(tabFrame)
            }
        }
    }

    /// The place pill can be wider than the face. A toolbar button beside the
    /// face must still receive taps in the empty corner above the pill.
    private var avatarTouchArea: TouchArea {
        if avatarIsInToolbar, presence.viewer.gameChat != nil, presence.status?.hasJustMet == true, let avatarSpot {
            // "Here with you" lies over the game's buttons and opens nothing, so a tap goes through to them.
            return .frame(avatarFrame.divided(
                atDistance: PresenceAvatar.outerSize.width, from: avatarSpot.isLeading ? .minXEdge : .maxXEdge).slice)
        }
        guard !playerOpensCard, avatarRowFrame.width < avatarFrame.width,
              avatarRowFrame.intersects(avatarFrame) else { return .frame(activeAvatarFrame) }
        let edge: CGRectEdge = avatarRowFrame.midY < avatarFrame.midY ? .minYEdge : .maxYEdge
        let pill = avatarFrame.divided(atDistance: avatarRowFrame.height, from: edge).remainder
        return .frames([avatarRowFrame, pill])
    }

    /// The bubble or its tab, its pill and notices, and the screen's window or its tab.
    private var smallCallFrames: [CGRect] {
        var frames = [bubble.showsTab ? tabFrame : bubbleFrame]
        if let session = center.session ?? lastSession, !bubble.showsTab {
            // An ended call's bubble has no pill (`CallBubbleLayer.placePill`).
            let hasPill = if case .ended = session.phase { false } else { presence.callPill != nil }
            if hasPill || CallNotices.showsAny(
                session, callout: presence.callCallout, together: presence.callTogether) {
                frames.append(bubbleNoticesFrame)
            }
        }
        if let screenWindow { frames.append(screenWindow.showsTab ? screenTabFrame : screenFrame) }
        return frames
    }
}

// MARK: Covering the app

extension CallOverlayModel {
    /// The full call screen while "Just us" can open from it, for the swipe in from its right edge
    /// that pulls the chat in over the app. The call shrinks to its bubble as the chat comes, as Chat
    /// in the ••• menu shrinks it, after the covers over the app close. One with unsaved work keeps the
    /// call where it is. The call comes back if the chat goes back.
    func chatWindowAbove(_ window: UIWindow?) -> CoupleChatWindowAbove? {
        guard let window, shownLayer == .screen, canOpenChat, center.session?.phase.isUnderWay == true
        else { return nil }
        return CoupleChatWindowAbove(
            window: window,
            stepAside: { [self] in
                guard AppCovers.close(then: {}) else { return false }
                presentation = .small
                return true
            },
            comeBack: { [self] in presentation = .full })
    }

    /// A finger landed on the window, or the last one lifted.
    func windowTouched(_ isTouched: Bool) {
        guard isTouched != self.isTouched else { return }
        self.isTouched = isTouched
        followCallScreen()
    }

    /// Covers the app once the call screen has arrived and nothing has moved it since. Called in
    /// the same change as anything that takes the screen away, before any view draws it, so the app
    /// is back before the screen starts to leave.
    fileprivate func followCallScreen() {
        guard shownLayer == .screen, layer == .screen, readyToCall == nil, !isTouched else {
            coverTask?.cancel()
            coverTask = nil
            if coversApp { coversApp = false }
            return
        }
        guard !coversApp, coverTask == nil else { return }
        coverTask = Task { [weak self] in
            try? await Task.sleep(for: Self.layerSettles)
            guard let self, !Task.isCancelled else { return }
            coverTask = nil
            coversApp = true
        }
    }

    /// Stops waiting on the overlay's transitions when the host leaves the hierarchy.
    func stopFollowingCalls() {
        readyToCall = nil
        coverTask?.cancel()
        coverTask = nil
        overlayLeaveTask?.cancel()
        overlayLeaveTask = nil
        if center.isOverlayShowingCall { center.isOverlayShowingCall = false }
    }

    /// Keeps `CallCenter.isOverlayShowingCall` true while a call or the ready-to-call screen is up,
    /// and for `layerSettles` after both clear while the call UI animates off screen.
    fileprivate func followCallOverlayVisibility() {
        if center.session != nil || readyToCall != nil {
            overlayLeaveTask?.cancel()
            overlayLeaveTask = nil
            if !center.isOverlayShowingCall { center.isOverlayShowingCall = true }
            return
        }
        guard center.isOverlayShowingCall, overlayLeaveTask == nil else { return }
        overlayLeaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.layerSettles)
            guard let self, !Task.isCancelled else { return }
            overlayLeaveTask = nil
            if center.session == nil, readyToCall == nil {
                center.isOverlayShowingCall = false
            }
        }
    }
}

// MARK: After a call that did not happen

extension CallOverlayModel {
    /// Closes the no-answer screen and calls again through `CallStarter`, as a phone button does,
    /// so the night question applies. The screen closes first, because that question is an alert
    /// in the app's window under this one.
    func callAgain(with starter: CallStarter?) {
        let video = center.session?.isVideo ?? false
        let partnerName = participants.partnerName
        center.engine.dismissEnded()
        AppCovers.close { starter?.start(partnerName: partnerName, video: video) }
    }

    /// Declines the partner's ringing call with a message for "Just us". The message is saved in
    /// the outbox first, then the call is declined, then the outbox sends. The server writes the
    /// message even when the ring has stopped by then. A newer call that rings or shows by the
    /// time the message is saved stays, and the message still goes with the call it answers.
    func decline(withReply text: String) {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, let account, let session = center.session, session.direction == .incoming else {
            return
        }
        let center = center
        Task {
            do {
                try await CallFollowUp.queueDeclineReply(reply, callID: session.id, from: account)
            } catch {
                await NotificationQuickActionHandler.reportReplyNotSent()
            }
            if center.session?.id == session.id {
                center.engine.decline()
                // A screen held for the message has nothing more to wait for.
                center.engine.dismissEnded()
            }
            await CallFollowUp.flush(from: account)
        }
    }

    /// Declines with a message, for the ringing screen's Message button. Nil without a couple,
    /// and then the button does not show.
    var declineWithReply: ((String) -> Void)? {
        guard account != nil else { return nil }
        return { [weak self] text in self?.decline(withReply: text) }
    }

    /// The box for the person's own message opened or closed. Closing it lets go of a screen
    /// that was held for it after the ring stopped.
    func setWritingReply(_ isWriting: Bool) {
        isWritingReply = isWriting
        if !isWriting, let session = center.session, session.isEnded, !session.holdsEndedScreen {
            // In a moment, so a message that is being sent closes the screen itself. A newer
            // call's screen stays.
            Task { [center] in
                try? await Task.sleep(for: .milliseconds(300))
                guard center.session?.id == session.id else { return }
                center.engine.dismissEnded()
            }
        }
    }
}
