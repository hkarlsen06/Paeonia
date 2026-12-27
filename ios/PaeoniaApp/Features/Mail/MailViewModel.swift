import Foundation
import Observation
import UIKit
#if DEBUG
import OSLog
#endif

/// A screen inside the Mail sheet, over the mailbox.
enum MailRoute: Hashable {
    case reader(UUID)
    case composer
}

/// The Mail sheet, the mailbox with `path` pushed on top. Each request is its own value, so
/// asking for the same letter twice opens it twice.
struct MailPresentation: Identifiable {
    let id = UUID()
    var path: [MailRoute] = []
    var tab: MailboxTab = .received
}

/// A problem to tell the person about. Each one is new, so the same problem twice shows twice.
struct MailNotice: Identifiable, Equatable {
    let id = UUID()
    let error: MailError
}

/// This person's Mail for the Mail card and the mailbox, and the letter they are writing.
///
/// The waiting letters and the newest page of each list come from the cache, so both show
/// offline. Older pages load while the mailbox is open and go when it closes. Sending and
/// opening need a connection. A letter's photo stays on this phone only while the letter is
/// on one of its lists.
@Observable
final class MailViewModel {
    private(set) var snapshot = MailSnapshot()
    /// The lists as the mailbox shows them, with the older pages loaded so far.
    private(set) var lists: [MailboxTab: MailPage] = [:]
    private(set) var loadingOlder: Set<MailboxTab> = []
    /// What the composer's delivery step offers. Nil until the composer read it.
    private(set) var deliveryOptions: MailDeliveryOptions?
    /// Why the last read of the delivery options failed. Nil once one succeeds.
    private(set) var deliveryOptionsFailure: PaeoniaFailure?
    private(set) var openingLetterID: UUID?
    private(set) var notice: MailNotice?
    var presentation: MailPresentation? {
        didSet {
            if presentation?.id != oldValue?.id { pendingLetterID = nil }
            if presentation == nil, oldValue != nil { dropOlderPages() }
        }
    }
    /// The page where a letter is hidden covers Us.
    var isHidingLetter = false
    /// Its envelope is on the screen, so notices wait until it is closed or the letter is back.
    var isSealingLetter = false

    let composer: LetterComposer

    @ObservationIgnored private let cache: any MailCaching
    @ObservationIgnored private let searchArchive: HistoryArchive
    /// Nil when the server client can't be set up (previews), so a send reports a failure.
    @ObservationIgnored private let gateway: (any MailGateway)?
    @ObservationIgnored private let operationProvider: any SyncClientOperationProviding
    @ObservationIgnored private let evictPhotos: @Sendable ([UUID]) async -> Void
    @ObservationIgnored private var ownerUserID: UUID?
    @ObservationIgnored private var coupleID: UUID?
    @ObservationIgnored private var reloadGeneration = 0
    /// The last read of the stored letters failed, as while the phone is locked.
    @ObservationIgnored private var lettersAreUnread = false
    @ObservationIgnored private var deliveryReadID: UUID?
    /// A letter a push or link asked for before this phone had it. It opens when it arrives.
    @ObservationIgnored private var pendingLetterID: UUID?
    /// The hidden letter Us follows, so a change to it from the mailbox stays hidden.
    @ObservationIgnored var goodbyeLetter: GoodbyeLetter?
    /// The zone this phone remembers for the partner (`GoodbyeNotes.partnerZoneID`). The composer
    /// gets it only while the server says that they share their location.
    @ObservationIgnored var partnerZoneID: String? {
        didSet { if partnerZoneID != oldValue { followPartnerZone() } }
    }
    /// The last letter this person took back before it arrived, so Us offers to hide a new one.
    private(set) var unsentLetterID: UUID?
    #if DEBUG
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Mail"
    )
    #endif

    private static let olderPageSize = 25

    init(
        cache: (any MailCaching)? = nil,
        gateway: (any MailGateway)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        searchArchive: HistoryArchive = .shared,
        evictPhotos: (@Sendable ([UUID]) async -> Void)? = nil
    ) {
        self.cache = cache ?? FileMailCache.shared
        self.gateway = gateway ?? (try? LiveMailGateway.live())
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.searchArchive = searchArchive
        self.evictPhotos = evictPhotos ?? MailLetterPhotoCache.evict
        composer = LetterComposer(cache: self.cache, gateway: self.gateway, operationProvider: self.operationProvider)
    }

    func list(_ tab: MailboxTab) -> MailPage {
        lists[tab] ?? snapshot[tab]
    }

    var received: [Letter] { list(.received).letters }
    var sent: [Letter] { list(.sent).letters }
    /// Letters that arrived and wait to be opened, oldest first. The Us tab badge counts them.
    var waiting: [Letter] { MailTimeline.waiting(snapshot.waiting, for: ownerUserID) }
    /// Letters this person opens when the moment on the envelope comes. No badge counts them.
    var forLater: [Letter] { snapshot.forLater ?? [] }

    func letter(id: UUID) -> Letter? {
        received.first { $0.id == id } ?? sent.first { $0.id == id }
            ?? (snapshot.waiting + forLater).first { $0.id == id }
    }

    func present(_ presentation: MailPresentation = MailPresentation()) {
        self.presentation = presentation
    }

    /// Opens Mail for a push or link, on `letterID` when this phone has it. Otherwise the
    /// mailbox shows, and the letter opens over it when the live feed brings it. False when a
    /// newer link took over meanwhile.
    func presentLink(_ letterID: UUID?, isCurrent: () -> Bool) async -> Bool {
        await reload()
        guard isCurrent() else { return false }
        let known = letterID.flatMap(letter(id:))
        present(MailPresentation(path: known.map { [.reader($0.id)] } ?? []))
        if known == nil { pendingLetterID = letterID }
        return true
    }

    func configure(ownerUserID: UUID?, coupleID: UUID?) async {
        if self.ownerUserID != ownerUserID || self.coupleID != coupleID { clearDeliveryOptions() }
        // The first account needs no reset, so a sheet asked for before it keeps showing.
        if self.ownerUserID != nil, self.ownerUserID != ownerUserID {
            snapshot = MailSnapshot()
            lists = [:]
            notice = nil
            closeScreens()
        }
        self.ownerUserID = ownerUserID
        self.coupleID = coupleID
        await composer.load(ownerUserID: ownerUserID)
        await reload()
    }

    /// A couple that arrives after launch keeps a sheet a push opened. A change of couple closes
    /// it and reads the letter being written again, which a privacy purge may have removed.
    func updateCoupleID(_ coupleID: UUID?) async {
        guard self.coupleID != coupleID else { return }
        let hadCouple = self.coupleID != nil
        self.coupleID = coupleID
        clearDeliveryOptions()
        guard hadCouple else { return }
        closeScreens()
        await composer.load(ownerUserID: ownerUserID)
    }

    func observeStoreChanges() async {
        for await change in LocalStoreChanges.changes(in: .mail) {
            guard !Task.isCancelled else { return }
            guard change.ownerUserID == nil || change.ownerUserID == ownerUserID else { continue }
            await reload()
        }
    }

    /// iOS can start the app on a locked phone, such as for a push, where the stored letters and
    /// the letter being written can't be read. Reads them once they can be.
    func observeUnlocks(in center: NotificationCenter = .default) async {
        await withTaskGroup { group in
            for name in [
                UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification,
            ] {
                group.addTask { [weak self] in
                    for await _ in center.notifications(named: name).map({ _ in }) {
                        await self?.reloadIfUnread()
                    }
                }
            }
        }
    }

    private func reloadIfUnread() async {
        guard lettersAreUnread || composer.isUnread else { return }
        await reload()
    }

    /// Reads the cache again. Letters that can't be read now stay as they are shown. The letter
    /// being written is the composer's, which reads it again only when it has to.
    func reload() async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        guard let ownerUserID else {
            snapshot = MailSnapshot()
            lists = [:]
            return
        }
        let read = try? await cache.snapshot(ownerUserID: ownerUserID)
        guard generation == reloadGeneration, self.ownerUserID == ownerUserID else { return }
        lettersAreUnread = read == nil
        let changedBefore = composer.draft?.changing.flatMap(letter(id:))
        if let read {
            snapshot = read
            for tab in Array(lists.keys) {
                lists[tab] = MailTimeline.merged(read[tab], keeping: lists[tab] ?? read[tab], in: tab)
            }
        }
        await composer.reloadIfNeeded()
        guard let stored = read else { return }
        settle(stored.sent.letters, changedBefore: changedBefore)
        if let pendingLetterID, letter(id: pendingLetterID) != nil, presentation != nil {
            presentation?.path.append(.reader(pendingLetterID))
            self.pendingLetterID = nil
        }
        await evictPhotosNoLongerShown()
    }

    /// Loads the page after the last letter of `tab` the mailbox shows.
    func loadOlder(_ tab: MailboxTab) async {
        guard let before = list(tab).nextBefore, let gateway, !loadingOlder.contains(tab) else { return }
        loadingOlder.insert(tab)
        defer { loadingOlder.remove(tab) }
        do {
            let page = try await gateway.olderLetters(in: tab, before: before, limit: Self.olderPageSize)
            // The list as it is now, since a letter on it may have changed during the request.
            let latest = list(tab)
            guard latest.nextBefore == before else { return }
            let shown = Set(latest.letters.map(\.id))
            lists[tab] = MailPage(
                letters: latest.letters + page.letters.filter { !shown.contains($0.id) },
                nextBefore: page.nextBefore
            )
            await evictPhotosNoLongerShown()
        } catch {
            post(PaeoniaFailure(error) == .offline ? .loadOffline : .loadFailed)
        }
    }

    private func clearDeliveryOptions() {
        deliveryReadID = nil
        composer.partnerZone = nil
        deliveryOptions = nil
        deliveryOptionsFailure = nil
    }

    /// Keep current choices through a connection drop. Ignore an older response
    /// after a change of partner, a refusal or a newer read.
    func loadDeliveryOptions() async {
        guard let gateway else { return }
        let readID = UUID()
        deliveryReadID = readID
        do {
            let options = try await gateway.deliveryOptions(at: .now)
            guard deliveryReadID == readID, !Task.isCancelled else { return }
            deliveryOptions = options
            deliveryOptionsFailure = nil
        } catch {
            guard deliveryReadID == readID, !Task.isCancelled else { return }
            let failure = PaeoniaFailure(error)
            if failure != .offline, !PaeoniaConvexClient.isRetryableTransientError(error) {
                deliveryOptions = nil
            }
            deliveryOptionsFailure = failure
        }
        followPartnerZone()
        if composer.draft?.step == .delivery { suggestDelivery() }
    }

    // MARK: Reading

    /// Opens a letter this person received. Returns it with its note and photo, or nil and
    /// posts a notice when it could not be opened.
    func open(_ letter: Letter) async -> Letter? {
        if letter.state == .opened { return letter }
        guard letter.recipientUserID == ownerUserID, openingLetterID == nil, let gateway else { return nil }
        openingLetterID = letter.id
        defer { openingLetterID = nil }
        let stamp = await writeStamp()
        do {
            let opened = try await gateway.open(id: letter.id)
            await save(stamp: stamp) { snapshot in
                snapshot.waiting.removeAll { $0.id == opened.id }
                snapshot.forLater?.removeAll { $0.id == opened.id }
                if let index = snapshot.received.letters.firstIndex(where: { $0.id == opened.id }) {
                    snapshot.received.letters[index] = opened
                } else if opened.deliveryKind == .openWhen {
                    // It joins the letters that arrived once it is opened.
                    snapshot.received.letters.insert(opened, at: 0)
                }
            }
            replaceShown(opened)
            return opened
        } catch {
            #if DEBUG
            logger.error("Opening a letter failed: \(error.logDescription)")
            #endif
            let failure = MailError(opening: error)
            if failure == .letterGone {
                await forget(letter.id, stamp: stamp)
            }
            post(failure)
            return nil
        }
    }

    /// Deletes one of this person's letters for both partners. `unsending` says that they were asked
    /// about a letter that had not arrived. If it arrived since, it stays with the partner.
    func delete(_ letter: Letter, unsending: Bool) async -> Bool {
        guard letter.authorUserID == ownerUserID, let gateway else { return false }
        let stamp = await writeStamp()
        do {
            try await gateway.delete(
                id: letter.id, unsending: unsending, operation: operationProvider.makeOperation()
            )
            composer.endChange(of: letter)
            await forget(letter.id, stamp: stamp)
            if unsending { unsentLetterID = letter.id }
            PaeoniaHaptics.destructiveActionConfirmed()
            return true
        } catch {
            post(MailError(deleting: error, hidesLetter: unsending && goodbyeLetter?.letterID == letter.id))
            return false
        }
    }

    // MARK: Notices

    func post(_ error: MailError) {
        notice = MailNotice(error: error)
    }

    /// The notice `id`, once. Whichever Mail screen is showing takes it.
    func takeNotice(_ id: UUID) -> MailError? {
        guard let notice, notice.id == id else { return nil }
        self.notice = nil
        return notice.error
    }
}

// MARK: Storage

extension MailViewModel {
    private struct WriteStamp {
        let ownerUserID: UUID?
        let generation: Int
    }

    private func writeStamp() async -> WriteStamp {
        WriteStamp(ownerUserID: ownerUserID, generation: await cache.purgeGeneration)
    }

    /// Writes a change this phone made into the cache, unless the account changed or a
    /// privacy purge ran since `stamp` was taken.
    private func save(stamp: WriteStamp, _ change: @escaping @Sendable (inout MailSnapshot) -> Void) async {
        guard let owner = stamp.ownerUserID, owner == ownerUserID else { return }
        guard await cache.update(ownerUserID: owner, ifGeneration: stamp.generation, change) else { return }
        LocalStoreChanges.post(.mail, ownerUserID: owner)
        await reload()
    }

    /// Takes a letter that is gone off every list on this phone.
    private func forget(_ letterID: UUID, stamp: WriteStamp) async {
        for tab in Array(lists.keys) {
            lists[tab]?.letters.removeAll { $0.id == letterID }
        }
        if let ownerUserID, ownerUserID == stamp.ownerUserID, let coupleID,
           await cache.purgeGeneration == stamp.generation {
            await searchArchive.forgetLetter(letterID, of: .init(userID: ownerUserID, coupleID: coupleID))
        }
        await save(stamp: stamp) { snapshot in
            snapshot.waiting.removeAll { $0.id == letterID }
            snapshot.forLater?.removeAll { $0.id == letterID }
            snapshot.received.letters.removeAll { $0.id == letterID }
            snapshot.sent.letters.removeAll { $0.id == letterID }
        }
        await evictPhotosNoLongerShown()
    }

    private func replaceShown(_ letter: Letter) {
        for tab in Array(lists.keys) {
            guard let index = lists[tab]?.letters.firstIndex(where: { $0.id == letter.id }) else { continue }
            lists[tab]?.letters[index] = letter
        }
    }

    private func dropOlderPages() {
        lists = [:]
        Task { await evictPhotosNoLongerShown() }
    }

    /// Records the photos of every letter on a list, the older pages too, and removes from this
    /// phone the ones whose letter left every list.
    private func evictPhotosNoLongerShown() async {
        guard let ownerUserID else { return }
        let lettersShown = snapshot.letters + lists.values.flatMap(\.letters)
        let gone = await cache.trackPhotos(Set(lettersShown.compactMap(\.mediaAssetID)), ownerUserID: ownerUserID)
        if !gone.isEmpty { await evictPhotos(Array(gone)) }
    }
}

// MARK: Sending

extension MailViewModel {
    /// Sends the letter being written. Posts a notice when it was not sent, and the letter
    /// stays as it was, so trying again sends the same one. The composer's `sentLetterID`
    /// tells the screen it went. Also posts a notice when the letter had already gone without
    /// the author's last changes, which stay in the composer as a new letter.
    func send() async {
        let changing = composer.draft?.changing
        let stamp = await writeStamp()
        // The live feed may have turned the change into a new letter meanwhile, and said so.
        guard composer.draft?.changing == changing else { return }
        let asked = composer.draft?.content.delivery
        var outcome = await composer.send(coupleID: coupleID)
        if case .failed = outcome {
            // A lost answer is not a lost letter. The live feed may have shown it while the send ran.
            let sent = snapshot.sent.letters
            let seen = changing == nil ? composer.forgetSent(sent) : composer.settleChange(sent)
            if seen != .ignored { outcome = seen }
        }
        if case let .sent(letter) = outcome, hidOldTime(letter, asked: asked) { post(.oldTimeSaved) }
        await finish(outcome, stamp: stamp, isChange: changing != nil)
    }

    private func finish(_ outcome: LetterSendOutcome, stamp: WriteStamp, isChange: Bool) async {
        switch outcome {
        case let .sent(letter):
            guard let letter else { return }
            // The seal on a hidden letter has its own tap (`HiddenLetterSealing`).
            if !composer.sentIsHidden { PaeoniaHaptics.answerSent() }
            await storeSent(letter, stamp: stamp, isChange: isChange)
        case let .sentWithoutLastChanges(letter):
            await storeSent(letter, stamp: stamp)
            post(lastChangesMissing(from: letter))
        case let .notChanged(error):
            post(error)
        case let .failed(error):
            await report(error)
        case .ignored:
            break
        }
    }

    private func report(_ error: MailError) async {
        #if DEBUG
        logger.error("Sending a letter failed: \(String(describing: error))")
        #endif
        post(error)
        switch error {
        case .meetingUnavailable, .changeMeetingUnavailable, .partnerNeedsUpdate:
            // The refused choice stays unavailable even if the refresh times out.
            clearDeliveryOptions()
            await loadDeliveryOptions()
        case .changePhotoChanged:
            composer.keepLetterPhoto(composer.draft?.changing.flatMap(letter(id:))?.mediaAssetID)
        default:
            break
        }
    }

    /// A new letter goes to the top of the Sent list. A change keeps the letter's place, and a
    /// photo it replaced leaves this phone once no list shows it.
    private func storeSent(_ letter: Letter, stamp: WriteStamp, isChange: Bool = false) async {
        if isChange { replaceShown(letter) }
        await save(stamp: stamp) { snapshot in
            let index = snapshot.sent.letters.firstIndex { $0.id == letter.id }
            if isChange {
                if let index { snapshot.sent.letters[index] = letter }
                return
            }
            if let index { snapshot.sent.letters.remove(at: index) }
            snapshot.sent.letters.insert(letter, at: 0)
        }
    }

    /// Opens the composer on a change to `letter`, which this person sent and which has not
    /// arrived. False while another letter is being written, which stays as it is, or while the
    /// stored draft can't be read, and the person is told.
    func change(_ letter: Letter) -> Bool {
        guard letter.authorUserID == ownerUserID, letter.state == .sealed else { return false }
        let goodbye = goodbyeLetter?.letterID == letter.id ? goodbyeLetter?.goodbye : nil
        if composer.startChange(of: letter, goodbye: goodbye) { return true }
        if composer.draft != nil { post(.finishOtherLetterFirst) }
        if composer.isUnread {
            post(.openFailed)
            Task { await composer.reloadIfNeeded() }
        }
        return false
    }
}

extension MailViewModel {
    /// Reads older pages until the mailbox has `letterID`, for a letter Search found further back.
    func loadOlder(through letterID: UUID) async {
        for tab in [MailboxTab.received, .sent] {
            while letter(id: letterID) == nil, let before = list(tab).nextBefore {
                await loadOlder(tab)
                // A failed read leaves the list where it was.
                guard list(tab).nextBefore != before else { break }
            }
        }
    }
}
