import Observation
import SwiftUI

/// The partner's presence: where the partner is, this person's own "Show when I'm here", what this
/// phone tells the partner, and how the partner's avatar is drawn with the notice it shows.
/// `MainTabView` owns one and runs it while the app is in the foreground for the signed-in couple, and
/// during a call with the app in the background too, so Picture in Picture shows where the partner is.
///
/// Two sources say where the partner is. The couple's presence room on the relay hears the partner's
/// phone connect, move and leave as it happens, so it decides while this phone is connected to it.
/// The server's rooms (`appPresence:get_partner_presence`) decide otherwise, and always say whether
/// either partner hides their presence. A partner this phone can no longer hear about stays as last
/// known, so a dropped connection never looks like the partner leaving.
@MainActor
@Observable
final class PartnerPresenceModel {
    /// Nil until this phone first knows, and again after a change of couple.
    private(set) var partner: PartnerState?
    /// "Show when I'm here", as the switch shows it. It moves at once and goes back if the save fails.
    private(set) var showsPresence = true
    /// A reading has said what "Show when I'm here" is. The switch waits for it.
    private(set) var isSettingLoaded = false
    /// The partner hides their presence, while this person shows theirs.
    var partnerHidesPresence: Bool {
        reading.map { $0.showsPresence && !$0.partnerShowsPresence } ?? false
    }
    private var pill: PresencePill
    /// Where a tap on the avatar asked to go. `MainTabView` opens it and clears it.
    private(set) var openRequest: PresenceDestination?
    /// What this person has on screen. `MainTabView` keeps it current. Opening or closing the
    /// drawing tells the server at once, not at the next heartbeat.
    var viewer = PresenceViewerPlace() {
        didSet {
            if isRunning, isHere, confirmedShowsPresence, viewer.isDrawing != oldValue.isDrawing { enqueueInApp(true) }
            if viewer.place != oldValue.place {
                clearActivityPill()
                sendOwnPresence()
            }
            dropNoticesAboutTheScreen()
            followTogether(isNews: isFollowingLive)
        }
    }
    /// The memory photo this person has on screen. `MemoryDetailView` keeps it current, apart from
    /// `viewer`, which `MainTabView` sets whole. A new photo tells the partner at once.
    var memoryPhoto: MemoryPhotoPlace? {
        didSet {
            if isRunning, isHere, confirmedShowsPresence, memoryPhoto != oldValue { enqueueInApp(true) }
        }
    }
    /// Paeonia is in front. A run with the app in the background follows the partner and tells them
    /// this person left, so the partner never sees them here while they are in another app.
    /// `MainTabView` keeps it current.
    var isHere = true {
        didSet {
            guard isRunning, isHere != oldValue else { return }
            sendOwnPresence()
            if !isHere {
                clearActivityPill()
                dropPartnerSeesYou()
                leaveRoom()
            } else if confirmedShowsPresence {
                enqueueInApp(true)
            }
        }
    }
    /// When the partner last left the app, from the server (`memberStatus:get_partner_status`).
    /// `MainTabView` keeps it current.
    var lastInAppAt: Date? {
        didSet { if lastInAppAt != oldValue { resolve() } }
    }
    /// The call that shows in the avatar's place. The call overlay keeps it current.
    var callCover = PresenceCallCover.none {
        didSet {
            if callCover != .none {
                clearActivityPill()
                dropPartnerSeesYou()
            }
            if callCover == .none || (callCover == .small && callNotice?.isFullScreenOnly == true) {
                setCallNotice(nil)
            }
            if callCover == .none { callTogether = nil }
            if (callCover == .fullScreen) != (oldValue == .fullScreen) {
                sendOwnPresence()
                if isRunning, isHere, confirmedShowsPresence, viewer.isDrawing || memoryPhoto != nil {
                    enqueueInApp(true)
                }
            }
            followTogether(isNews: isFollowingLive)
        }
    }
    /// What the partner just did, which the call says while it covers the avatar, for a few seconds.
    private(set) var callNotice: PresenceNotice?
    /// What the partner opened from Together, which the call says until this person opens or closes
    /// it, or is already there. It has no time and lives apart from `callNotice`, so a message or a
    /// game's notice never replaces it.
    private(set) var callTogether: CallTogetherNotice?
    /// The screen has room for the avatar. Without it only a tab shows, which can't say anything. The
    /// avatar's layer keeps it current.
    @ObservationIgnored var hasRoomForAvatar = true
    /// The chats with a message from the partner this person has not read, newest first, which the
    /// avatar counts once its notice has gone. `MainTabView` keeps it current.
    var unreadChats: [ThreadChatSubject] = []
    /// The games where it is this person's turn, which Picture in Picture says while the partner is in
    /// one of them. `MainTabView` keeps it current.
    var yourTurnGames: Set<GameKind> = []
    /// Names a topic by key, or nil for a private one. `MainTabView` sets it.
    @ObservationIgnored var nameTopic: (String) -> String? = { _ in nil }
    /// Grows each time the partner opens "Just us" while this person is here, so its edge can
    /// peek in.
    private(set) var partnerOpenedCoupleChat = 0
    /// Changes each time the partner opens a game's chat while this person is here, so that
    /// game's chat can peek up under it.
    private(set) var partnerOpenedGameChat: PartnerGameChatOpen?
    /// The partner just got to where this person is, or this person to them, so the pill says "Here
    /// with you" for a moment before it goes, instead of vanishing as if the partner left.
    private(set) var hasJustMet = false

    /// Whether this phone has said that the partner sees this person too. Nil never says it.
    let partnerSeesYouMark: PartnerSeesYouMark?
    private let gateway: any PartnerPresenceGateway
    private let avatarVisibility: PresenceAvatarVisibility?
    private let heartbeatInterval: Duration
    private let noticeDuration: Duration
    private let metDuration: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: () -> Date
    /// The last reading of the server's rooms. It stays while the subscription is down.
    private var reading: PartnerPresenceReading?
    private enum Subscription { case waiting, live, disconnected }
    private var subscription = Subscription.disconnected
    private var room = PresenceRelayRoom()
    private var link: (any PresenceRelayLink)?
    private var relayTask: Task<Void, Never>?
    /// The last presence this phone sent to the room, so a change sends once.
    private var sentPresence: PresenceRelayMessage.Body?
    /// When this phone saw the partner leave during this run.
    private var awaySince: Date?
    /// This run already knew where the partner was, so a change it hears is news. The first reading
    /// of a run finds the partner where they already were.
    private var isFollowingLive = false
    private var deadlineTask: Task<Void, Never>?
    private var coupleID: UUID?
    /// The setting the server last confirmed.
    private var confirmedShowsPresence = true
    private var isSavingShowsPresence = false
    private var noticeTask: Task<Void, Never>?
    private var callNoticeTask: Task<Void, Never>?
    private var metTask: Task<Void, Never>?
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    private var showsActivityPill = false
    /// The partner is where this person is, as `hasJustMet` last saw it.
    private var isTogether = false
    /// The newest presence write. The next one waits for it, so a leave sent after a heartbeat
    /// reaches the server after it.
    private var lastWrite: Task<Void, Never>?
    /// Between the start and the end of `run`, when heartbeats go out.
    private var isRunning = false
    /// The newest `run`, the only one that may close the room and the socket.
    private var currentRun: UUID?

    /// The heartbeat comes 2.5 times per timeout (`APP_PRESENCE_TIMEOUT_MS`, 30 seconds).
    init(
        gateway: any PartnerPresenceGateway,
        avatarVisibility: PresenceAvatarVisibility? = nil,
        partnerSeesYouMark: PartnerSeesYouMark? = nil,
        heartbeatInterval: Duration = .seconds(12),
        noticeDuration: Duration = .seconds(5),
        metDuration: Duration = .seconds(2),
        mode: PresencePillMode = .avatar(notice: nil),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.gateway = gateway
        self.avatarVisibility = avatarVisibility
        self.partnerSeesYouMark = partnerSeesYouMark
        pill = PresencePill(chosen: mode)
        self.heartbeatInterval = heartbeatInterval
        self.noticeDuration = noticeDuration
        self.metDuration = metDuration
        self.sleep = sleep
        self.now = now
    }

    /// The tabs are being revealed and the launch link, if any, has opened its destination.
    /// Wait for that destination so a cover can start the avatar tucked away.
    var hasLaunched = true

    /// The partner shows as their avatar, here or away, while no call is up.
    var isShown: Bool { hasLaunched && status != nil }

    /// A saved profile can appear before a live reading, even offline. It never
    /// supplies a partner state to the card, calls or the rest of the app.
    var reservesAvatarSpace: Bool {
        if let partner { return partner != .hidden }
        if let avatarVisibility, let coupleID { return !avatarVisibility.isHidden(for: coupleID) }
        return subscription == .waiting
    }

    /// How the avatar is drawn.
    var mode: PresencePillMode { pill.mode }

    /// The person put the avatar away themselves, so it stays at its edge when no cover is up.
    var isPutAway: Bool {
        if case .tucked = pill.chosen { true } else { false }
    }

    /// The person brought the avatar out over what would tuck it away.
    var isOutOverCover: Bool { pill.cover == .broughtOut }

    /// Something over the app tucked the avatar away, not the person.
    var isTuckedByCover: Bool {
        if case .tucksAvatar = pill.cover { !isPutAway } else { false }
    }

    /// What the call's bubble says, while it still tells this person something new.
    var callCallout: PresenceCallout? {
        callNotice.flatMap { $0.concerns(viewer, isUnderCall: callCover == .fullScreen) ? $0.callout : nil }
    }

    var status: PresencePillStatus? {
        var status = PresencePillStatus(partner: partner, notice: mode.shownNotice, viewer: viewer)
        status?.hasJustMet = hasJustMet
        status?.showsActivityPill = showsActivityPill
        return status
    }

    /// Where this person is, as the partner sees it. The full call screen counts as the call.
    var ownPlace: AppPlace {
        callCover == .fullScreen ? .call : viewer.place
    }

    /// What the pill on the call says: where the partner is while it is not where this person is,
    /// "Here with you" while both have the call screen open or just after they met, or that they are
    /// in another app, because
    /// no picture of theirs turns gray on the call. Nil while either hides their presence.
    var callPill: PresencePlacePill.Content? {
        switch partner {
        case let .here(presence):
            guard let place = presence.place else { return nil }
            if place == .call, ownPlace == .call { return .withYou }
            if place == ownPlace { return hasJustMet ? .withYou : nil }
            return .place(place, title: place.pillTitle(topicTitle: topicTitle(place)))
        case .away:
            return .notInApp
        case .hidden, nil:
            return nil
        }
    }

    /// What Picture in Picture says about the partner. It shows only with the app in the background,
    /// where no chat is on screen, so typing in any chat counts.
    var pictureInPicture: CallPictureInPicturePresence {
        CallPictureInPicturePresence(partner: partner, together: callTogether, yourTurnGames: yourTurnGames)
    }

    /// What Message opens: the chat with the partner's newest unread message, or else
    /// `viewer.messageChat`. Nil while that chat is already on screen.
    var messageTarget: ThreadChatSubject? {
        let chat = unreadChats.first ?? viewer.messageChat
        return chat == viewer.visibleChat ? nil : chat
    }

    // MARK: - Running

    /// Follows the partner and, while `isHere`, says this person is here, until the task is
    /// cancelled. Then it says this person left. What it knew of the partner stays for the next run,
    /// so the avatar keeps its place while the app is in the background, unless the couple changed.
    func run(coupleID: UUID) async {
        if self.coupleID != coupleID { forget(coupleID: coupleID) }
        if partner == nil { subscription = .waiting }
        let heartbeat = Task { await beat() }
        let run = UUID()
        currentRun = run
        isRunning = true
        isFollowingLive = false
        clearActivityPill()
        connectRelay(coupleID: coupleID)
        defer {
            heartbeat.cancel()
            // A run that ends after the next one started leaves that run's room and socket alone.
            if currentRun == run {
                currentRun = nil
                isRunning = false
                clearActivityPill()
                leaveRoom()
                disconnectRelay()
                subscription = .disconnected
                deadlineTask?.cancel()
            }
        }
        for await reading in gateway.readings(coupleID: coupleID) {
            guard !Task.isCancelled else { return }
            apply(reading, coupleID: coupleID)
        }
    }

    private func forget(coupleID: UUID?) {
        self.coupleID = coupleID
        partner = nil
        reading = nil
        awaySince = nil
        room = PresenceRelayRoom()
        choose(pill.chosen.partnerLeft)
        setCallNotice(nil)
        callTogether = nil
    }

    /// A person who hides their presence sends no heartbeat. The server would only take them out
    /// of the room again.
    private func beat() async {
        while !Task.isCancelled {
            if isHere, confirmedShowsPresence { await enqueueInApp(true).value }
            try? await sleep(heartbeatInterval)
        }
    }

    private func leaveRoom() {
        let background = BackgroundTaskToken(name: "App presence")
        let write = enqueueInApp(false)
        Task {
            // Bound leave-room wait so a stalled tunnel socket doesn't burn the full background task window.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await write.value }
                group.addTask { try? await Task.sleep(for: .seconds(5)) }
                _ = await group.next()
                group.cancelAll()
            }
            background.end()
        }
    }

    @discardableResult
    private func enqueueInApp(_ isInApp: Bool) -> Task<Void, Never> {
        // Cancel superseded in-flight presence writes so stalled 20 s heartbeats never pile up serially.
        lastWrite?.cancel()
        let gateway = gateway
        // The full call screen covers the drawing and the photo, so the server hears neither under it.
        let isShowingScreen = isInApp && callCover != .fullScreen
        let isDrawing = isShowingScreen && viewer.isDrawing
        let memoryPhoto = isShowingScreen ? self.memoryPhoto : nil
        let write = Task {
            _ = try? await gateway.setInApp(isInApp, isDrawing: isDrawing, memoryPhoto: memoryPhoto)
        }
        lastWrite = write
        return write
    }

    private func apply(_ reading: PartnerPresenceReading?, coupleID: UUID) {
        // A dropped subscription says nothing about the partner.
        guard let reading else {
            subscription = .disconnected
            resolve()
            return
        }
        let bothShowedBefore = self.reading?.bothShow
        if reading.bothShow != bothShowedBefore {
            avatarVisibility?.setHidden(!reading.bothShow, for: coupleID)
        }
        self.reading = reading
        subscription = .live
        confirmedShowsPresence = reading.showsPresence
        isSettingLoaded = true
        if !isSavingShowsPresence { showsPresence = reading.showsPresence }
        // The relay gives no ticket while either hides their presence, so showing it again connects again.
        if reading.bothShow, bothShowedBefore == false { connectRelay(coupleID: coupleID) }
        resolve()
    }

    // MARK: - The relay

    private func connectRelay(coupleID: UUID) {
        disconnectRelay()
        guard let link = gateway.openRelay(coupleID: coupleID) else { return }
        self.link = link
        relayTask = Task { [weak self] in
            for await event in link.events {
                guard !Task.isCancelled else { return }
                self?.apply(event)
            }
        }
    }

    /// Closes the socket, which tells the partner at once that this person left. A moment in the
    /// background lets the close go out after the app leaves the front.
    private func disconnectRelay() {
        relayTask?.cancel()
        relayTask = nil
        guard let link else { return }
        self.link = nil
        let background = BackgroundTaskToken(name: "Presence relay")
        link.close()
        let sleep = sleep
        Task {
            try? await sleep(.seconds(1))
            background.end()
        }
        room.apply(.disconnected, now: now())
        sentPresence = nil
    }

    private func apply(_ event: PresenceRelayEvent) {
        room.apply(event, now: now())
        switch event {
        case .connected, .partnerJoined:
            // The partner's new socket, or this one, hears where this person is.
            sentPresence = nil
            sendOwnPresence()
        case .disconnected, .unavailable, .partnerLeft, .partner:
            break
        }
        resolve()
    }

    private func sendOwnPresence() {
        guard let link, let socket = room.ownSocket, confirmedShowsPresence else { return }
        let body = PresenceRelayMessage.Body(from: socket, here: isHere, place: isHere ? ownPlace : nil)
        guard body != sentPresence else { return }
        sentPresence = body
        link.send(body)
    }

    // MARK: - Where the partner is

    /// Works out where the partner is from both sources, and keeps what was known when neither can
    /// say.
    private func resolve() {
        let now = now()
        room.expire(now: now)
        scheduleDeadline()
        let next: PartnerState?
        if let reading, !reading.bothShow {
            next = .hidden
        } else if let relay = room.partner {
            switch relay {
            case let .here(place):
                next = .here(PartnerPresence(
                    place: place ?? reading?.partner?.place, memoryPhoto: reading?.partner?.memoryPhoto,
                    typing: reading?.partner?.typing))
            case .away:
                next = .away(since: awayTime)
            }
        } else if subscription == .live, let reading {
            next = reading.partner.map(PartnerState.here) ?? .away(since: awayTime)
        } else {
            next = nil
        }
        guard let next else { return }
        move(to: next, at: now)
    }

    /// The newer of when this phone saw the partner leave and when the server says they did.
    private var awayTime: Date? {
        [awaySince, lastInAppAt].compactMap { $0 }.max()
    }

    private func move(to next: PartnerState, at now: Date) {
        let previous = partner
        var next = next
        let isNews = isFollowingLive && isRunning
        isFollowingLive = isRunning
        if case .here = previous, case .away = next, isNews {
            awaySince = now
            next = .away(since: awayTime)
        }
        if case .here = next { awaySince = nil }
        guard next != previous else { return }
        partner = next
        followTogether(isNews: isNews)
        if case .hidden = next {
            choose(pill.chosen.partnerLeft)
            if callNotice?.isAboutPartner == true { setCallNotice(nil) }
        } else {
            choose(pill.chosen.keepingNotice { $0.isTrue(of: next) })
            if let callNotice, !callNotice.isTrue(of: next) { setCallNotice(nil) }
        }
        followActivity(from: previous, isNews: isNews)
        if isNews, case .here = previous, case .away = next { receive(.leftApp) }
    }

    /// Wakes the model when a partner socket's grace runs out, or the wait for one to report ends.
    private func scheduleDeadline() {
        deadlineTask?.cancel()
        guard let deadline = room.nextDeadline else { return }
        let delay = max(0, deadline.timeIntervalSince(now()))
        let sleep = sleep
        deadlineTask = Task { [weak self] in
            try? await sleep(.milliseconds(Int(delay * 1_000) + 50))
            guard !Task.isCancelled else { return }
            self?.resolve()
        }
    }

    // MARK: - Notices

    /// Shows a notice in the avatar for a few seconds, or keeps it until the toolbar closes. A notice
    /// that tells this person nothing new is dropped. That the partner left also waits for the avatar to
    /// come back from the edge, and never takes the place of other news.
    /// While a call covers the avatar, the call says it instead (`PresenceCallCover`), apart from the
    /// partner leaving the app, which the call's place pill already says.
    /// False while neither the avatar nor the call takes it, so the caller shows a banner instead.
    @discardableResult
    func receive(_ notice: PresenceNotice) -> Bool {
        guard isShown else { return false }
        switch (callCover, notice) {
        case (.none, _):
            return !notice.concerns(viewer) || receiveInAvatar(notice)
        case (.small, .message), (.small, .update):
            return false
        case (_, .leftApp):
            break
        case (.small, _), (.fullScreen, _):
            if notice.concerns(viewer) { setCallNotice(notice) }
        }
        return true
    }

    private func receiveInAvatar(_ notice: PresenceNotice) -> Bool {
        if notice == .leftApp {
            // Partners often leave right after a move or an answer. The gray face still says they left.
            if hasNews { return true }
        } else if !canSayNews {
            return false
        }
        choose(pill.chosen.receiving(notice))
        return true
    }

    /// Shows a notice in the avatar only while it is out with its toolbar closed, or on the full call
    /// screen. A notification has nowhere else to wait, so otherwise the caller shows a banner.
    func receiveNow(_ notice: PresenceNotice) -> Bool {
        switch callCover {
        case .none: guard case .avatar = mode, hasRoomForAvatar else { return false }
        case .small: return false
        case .fullScreen: break
        }
        return receive(notice)
    }

    /// Says that `kind` newly needs this person, on the full call screen or in the avatar. Seeing the
    /// Games tab clears its badge, so the badge alone could go unseen there. The game on screen says it
    /// itself. False while neither can say it, as while either partner hides their presence, so the
    /// caller shows a banner instead.
    func gameNeedsYou(_ kind: GameKind, _ need: GameNeed) -> Bool {
        let notice = PresenceNotice.game(kind, need)
        if callCover == .fullScreen {
            setCallNotice(notice)
            return true
        }
        return notice.concerns(viewer) ? receiveNow(notice) : true
    }

    /// The partner sees when this person is here, as the server says right now.
    var partnerSeesThisPerson: Bool {
        isShown && showsPresence && subscription == .live && reading?.bothShow == true
    }

    /// Says so in the avatar. False when it isn't so, a call, another notice or a pill is there, or the
    /// avatar is put away.
    func tellPartnerSeesYou() -> Bool {
        guard partnerSeesThisPerson, callCover == .none, status?.callout == nil, !showsActivityPill, !hasJustMet
        else { return false }
        return receiveNow(.partnerSeesYou)
    }

    /// It shows once, so it never comes back after the call, the cover or the trip out of the app that
    /// took it away.
    private func dropPartnerSeesYou() {
        choose(pill.chosen.keepingNotice { $0 != .partnerSeesYou })
    }

    /// A read, edited or withdrawn message can be waiting for the status card to close.
    func dismissChatNotices(where isStale: (ThreadChatSubject) -> Bool) {
        choose(pill.chosen.keepingNotice {
            if case let .message(message) = $0 { !isStale(message.chat) } else { true }
        })
        if case let .message(message) = callNotice, isStale(message.chat) { clearCallNotice() }
    }

    /// Drops a notice, shown or kept for later, about a game that no longer needs this person.
    func dropGameNotice(unlessIn needs: [GameKind: GameNeed]) {
        choose(pill.chosen.keepingNotice {
            if case let .game(kind, need) = $0 { needs[kind] == need } else { true }
        })
    }

    /// The avatar shows news, or keeps it for when it can.
    private var hasNews: Bool {
        switch pill.chosen {
        case let .avatar(notice), let .expanded(notice), let .tucked(_, notice): notice != nil && notice != .leftApp
        }
    }

    /// The avatar is out, or its card is open and shows the notice as it closes. At the edge it is only
    /// a tab, with a dot at most.
    private var canSayNews: Bool {
        if case .tucked = mode { false } else { hasRoomForAvatar || mode.isExpanded }
    }

    func clearNotice() {
        choose(pill.chosen.withoutNotice)
    }

    private func choose(_ chosen: PresencePillMode) {
        show(pill.choosing(chosen))
    }

    /// Moves to `next`, and times the notice it shows in the avatar. A notice the avatar keeps
    /// while it is put away starts its time when it shows.
    private func show(_ next: PresencePill) {
        guard next != pill else { return }
        clearActivityPill()
        if let notice = next.mode.shownNotice, notice != mode.shownNotice {
            noticeTask?.cancel()
            noticeTask = expire(notice)
        } else if next.mode.shownNotice == nil {
            noticeTask?.cancel()
        }
        pill = next
        if next.mode.shownNotice == nil { dropPartnerSeesYou() }
    }

    /// Shows `notice` on the call for as long as a notice shows in the avatar.
    private func setCallNotice(_ notice: PresenceNotice?) {
        callNoticeTask?.cancel()
        callNotice = notice
        guard let notice else { return }
        let duration = noticeDuration
        let sleep = sleep
        callNoticeTask = Task { [weak self] in
            try? await sleep(duration)
            guard !Task.isCancelled, let self, callNotice == notice else { return }
            callNotice = nil
        }
    }

    func clearCallNotice() {
        setCallNotice(nil)
    }

    func clearCallTogether() {
        callTogether = nil
    }

    private func expire(_ notice: PresenceNotice) -> Task<Void, Never> {
        let duration = noticeDuration
        let sleep = sleep
        return Task { [weak self] in
            try? await sleep(duration)
            guard !Task.isCancelled, let self, mode.shownNotice == notice else { return }
            clearNotice()
        }
    }

    // MARK: - Setting

    /// Turns "Show when I'm here" on or off. The switch moves at once, one save runs at a time, and a
    /// failed save puts back what the server last confirmed. False when the save failed.
    func setShowsPresence(_ shows: Bool) async -> Bool {
        guard shows != showsPresence else { return true }
        showsPresence = shows
        guard !isSavingShowsPresence else { return true }
        isSavingShowsPresence = true
        defer { isSavingShowsPresence = false }
        while showsPresence != confirmedShowsPresence {
            let desired = showsPresence
            do {
                confirmedShowsPresence = try await gateway.setShowsPresence(desired)
                if !confirmedShowsPresence, let coupleID { avatarVisibility?.setHidden(true, for: coupleID) }
                // Back in the room now, not at the next heartbeat.
                if confirmedShowsPresence, isHere { enqueueInApp(true) }
            } catch {
                showsPresence = confirmedShowsPresence
                return false
            }
        }
        return true
    }
}

extension PartnerPresenceModel {
    /// The photo the partner has on screen in memory `memoryID`. Nil while they look at no photo of it.
    /// Nil while the partner's place, when this phone knows it, is not this memory, such as the call.
    func partnerPhoto(in memoryID: UUID) -> UUID? {
        guard let presence = partner?.presence, let photo = presence.memoryPhoto, photo.memoryID == memoryID,
              presence.place.map({ $0 == .memory(memoryID) }) ?? true
        else { return nil }
        return photo.mediaAssetID
    }

    /// The name of the topic the partner has open or answers, for the pill. Nil for a private topic,
    /// which is never named outside it.
    func topicTitle(_ place: AppPlace) -> String? {
        switch place {
        case let .topic(key): nameTopic(key)
        case let .round(round): nameTopic(round.topicKey)
        default: nil
        }
    }
}

// MARK: - The avatar

extension PartnerPresenceModel {
    func expandStatusCard() {
        show(pill.showingStatus)
    }

    func collapse() {
        choose(pill.chosen.collapsed)
    }

    func tuck(_ edge: HorizontalEdge) {
        choose(pill.chosen.tucked(at: edge))
    }

    func untuck() {
        show(pill.untucked)
    }

    /// Something over the app needs the avatar's place, which puts it away at `edge` until the person
    /// brings it out. With nil, its place is free.
    func makeRoom(at edge: HorizontalEdge?) {
        show(edge.map { pill.covered(tuckingAt: $0) } ?? pill.uncovered)
    }

    /// Asks `MainTabView` to open `destination`.
    func open(_ destination: PresenceDestination) {
        openRequest = destination
    }

    /// The destination to open next. Taking it clears it.
    func takeOpenRequest() -> PresenceDestination? {
        defer { openRequest = nil }
        return openRequest
    }
}

extension PartnerPresenceModel {
    /// Says on the call that the partner opened something from Together. It is the call's news, so it
    /// shows while either partner hides their presence. False when the call doesn't say it, as when no
    /// call covers the avatar or this person is already there.
    func partnerOpenedTogether(_ notice: CallTogetherNotice) -> Bool {
        guard callCover != .none else { return false }
        callTogether = notice
        dropTogetherAlreadyHere()
        return callTogether != nil
    }
}

private extension PartnerPresenceModel {
    /// Only a live move can start the label. A first reading, a refresh of the
    /// same place or a move on this phone never replays it.
    func followActivity(from previous: PartnerState?, isNews: Bool) {
        let place = partner?.presence?.place
        guard place != previous?.presence?.place else {
            if status?.callout != nil { clearActivityPill() }
            return
        }
        clearActivityPill()
        guard isNews, let place else { return }
        noteOpenedChat(place)
        // The chat already peeks up over the board.
        if case let .chat(.game(game)) = place, viewer.gameChat == game { return }
        // The first precise report can follow an online reading without a place.
        guard previous?.presence?.place != nil, isHere, hasLaunched, callCover == .none,
              case .avatar = mode, status?.callout == nil,
              place != viewer.place, place.activitySymbol != nil else { return }
        let sleep = sleep
        activityTask = Task { [weak self] in
            try? await sleep(.seconds(2))
            guard !Task.isCancelled else { return }
            self?.showsActivityPill = true
            try? await sleep(.seconds(3))
            guard !Task.isCancelled else { return }
            self?.showsActivityPill = false
        }
    }

    /// "Just us" or a game's chat that the partner just opened, so its edge can peek in.
    func noteOpenedChat(_ place: AppPlace) {
        switch place {
        case .chat(.couple):
            partnerOpenedCoupleChat += 1
        case let .chat(.game(game)):
            partnerOpenedGameChat = PartnerGameChatOpen(
                kind: game.kind, count: (partnerOpenedGameChat?.count ?? 0) + 1)
        default:
            break
        }
    }

    func clearActivityPill() {
        activityTask?.cancel()
        activityTask = nil
        if showsActivityPill { showsActivityPill = false }
    }

    /// Notes whether the partner is where this person is. Meeting there, as news, shows "Here with
    /// you" for `metDuration`. The first reading of a run finds the partner where they already were.
    private func followTogether(isNews: Bool) {
        let together = partner?.presence?.place == ownPlace
        guard together != isTogether else { return }
        isTogether = together
        metTask?.cancel()
        hasJustMet = together && isNews
        guard hasJustMet else { return }
        let sleep = sleep
        let duration = metDuration
        metTask = Task { [weak self] in
            try? await sleep(duration)
            guard !Task.isCancelled else { return }
            self?.hasJustMet = false
        }
    }

    /// A notice about what this person now has on screen goes, so it does not come back when they
    /// leave it.
    func dropNoticesAboutTheScreen() {
        choose(pill.chosen.keepingNotice { $0.concerns(viewer) })
        if let callNotice, !callNotice.concerns(viewer, isUnderCall: callCover == .fullScreen) {
            setCallNotice(nil)
        }
        dropTogetherAlreadyHere()
    }

    func dropTogetherAlreadyHere() {
        if callTogether?.isDone(at: viewer.place) == true { callTogether = nil }
    }
}
