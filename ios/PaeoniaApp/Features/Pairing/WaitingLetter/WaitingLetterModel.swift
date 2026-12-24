import Foundation
import Observation

/// The letter this person writes while they wait for their partner, and its way to them. The
/// root owns one. The invite screen writes in it, and the give screen and the card on Us hand it
/// over. The phone's file is the truth: every change is made there in one step, so nothing here
/// brings back a letter that a sign-out or an ended relationship removed.
///
/// Nothing about it is counted or sent anywhere before its author gives it, a screen name included.
@Observable
final class WaitingLetterModel {
    /// What the root knows about the person right now.
    struct Circumstances: Equatable {
        var owner: UUID?
        /// The couple they are in, once the access check has said so.
        var couple: UUID?
        /// Their last relationship, once it has ended.
        var ended: WaitingLetter.Ended?
        /// False until the access check has answered, when `couple` says nothing yet.
        var isKnown = true
        /// The app is in front, so a file that was locked can be read again.
        var isActive = true
        /// The person has left the app.
        var isInBackground = false
    }

    enum Delivery: Equatable {
        case idle
        case sending
        /// Several tries failed. The letter stays here and goes out on a later one.
        case failed
    }

    private(set) var letter: WaitingLetter?
    /// The phone's file has been read, so there is a letter or none.
    private(set) var isReady = false
    private(set) var delivery = Delivery.idle
    /// Goes up when the person asks to send again. The root starts `deliver` anew for each.
    private(set) var sendRequests = 0
    private(set) var isLeaving = false
    /// The partner joined today or yesterday (`WaitingLetter.isPartnerNew`).
    private(set) var isPartnerNew = true
    /// The phone refused the last save, as when it is full. The words are only in memory.
    private(set) var isUnsaved = false
    /// The give screen is up. The root shows it.
    var isGiving = false
    /// The give screen came up after the celebration once, so Continue goes on to Us next time.
    private(set) var hasAskedAfterCelebration = false
    /// The person came back to their invitation another time, so its screen offers the letter.
    private(set) var hasReturned = false
    /// The card on Us has said that the partner is here while the person had it in front of them.
    @ObservationIgnored var hasGreetedOnUs = false

    @ObservationIgnored private var circumstances = Circumstances()
    /// The invite screen has been up since the app was opened.
    @ObservationIgnored private var isInviting = false
    @ObservationIgnored private var leftAt: Date?
    /// The letter in memory has been written to the phone. One that was and is gone was purged.
    @ObservationIgnored private var isStored = false
    @ObservationIgnored private var invitationEnd: Date?
    @ObservationIgnored private let store: any WaitingLetterStoring
    @ObservationIgnored private let makeGateway: () throws -> any MailGateway
    @ObservationIgnored private let makePairingService: () throws -> any PairingServicing
    @ObservationIgnored private let operations: any SyncClientOperationProviding
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let now: () -> Date

    init(
        store: any WaitingLetterStoring = WaitingLetterStore.shared,
        makeGateway: @escaping () throws -> any MailGateway = { try LiveMailGateway.live() },
        makePairingService: @escaping () throws -> any PairingServicing = { try RemotePairingService.live() },
        operations: (any SyncClientOperationProviding)? = nil,
        retryDelays: [Duration] = [0, 2, 5, 15, 30, 60, 120].map(Duration.seconds),
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.makeGateway = makeGateway
        self.makePairingService = makePairingService
        self.operations = operations ?? SyncClientOperationFactory.shared
        self.retryDelays = retryDelays
        self.now = now
    }

    // MARK: Following the person

    /// Reads the letter again and settles it with what happened since.
    func follow(_ circumstances: Circumstances) {
        if circumstances.owner != self.circumstances.owner {
            letter = nil
            isStored = false
            isUnsaved = false
            isReady = false
            isGiving = false
            invitationEnd = nil
        }
        if circumstances.couple != self.circumstances.couple {
            hasAskedAfterCelebration = false
            hasGreetedOnUs = false
            isGiving = false
        }
        followVisits(circumstances)
        self.circumstances = circumstances
        guard let owner = circumstances.owner else { return }
        let written = letter
        do {
            let settled = try store.update(ownerUserID: owner) { [isStored, isUnsaved, now] stored in
                // Words the phone could not take are newer than its file. A file that is gone was
                // purged, and nothing brings it back.
                if isUnsaved, let written, stored?.id == written.id || !isStored { stored = written }
                guard circumstances.isKnown else { return }
                stored = stored?.settled(couple: circumstances.couple, ended: circumstances.ended, now: now())
            }
            letter = settled
            isStored = settled != nil
            isUnsaved = false
            isReady = true
        } catch {
            // The phone is locked or the disk refused. The next look tries again.
            isReady = letter != nil
        }
        if letter == nil { delivery = .idle }
        isPartnerNew = letter?.isPartnerNew(on: now()) ?? true
        // It stays on the card for the whole visit, and is old news on the next one.
        if circumstances.isInBackground, hasGreetedOnUs { meetPartner() }
    }

    /// How long the app is away before the person comes back another time. Sending the code in
    /// Messages, or waiting a moment for an answer there, belongs to inviting.
    static let anotherTime: TimeInterval = 10 * 60

    /// The invite screen is up. `isReturning` when this phone already had the invitation. That counts
    /// only the first time after the app was opened, since the screen can be built again in between.
    func openInvitation(isReturning: Bool) {
        guard !isInviting else { return }
        isInviting = true
        hasReturned = isReturning
    }

    private func followVisits(_ next: Circumstances) {
        let hasJoined = next.couple != nil && next.couple != circumstances.couple
        if hasJoined || next.owner != circumstances.owner {
            isInviting = false
            hasReturned = false
        }
        if next.isInBackground {
            leftAt = leftAt ?? now()
        } else if let left = leftAt {
            leftAt = nil
            if isInviting, now().timeIntervalSince(left) >= Self.anotherTime { hasReturned = true }
        }
    }

    /// The invitation on screen runs out at `date`, and the letter is deleted some time after.
    func invitationRunsOut(at date: Date) {
        invitationEnd = date
        guard letter != nil, letter?.deletesOn != deletesOn else { return }
        change { [deletesOn] in $0.deletesOn = deletesOn }
    }

    /// When the letter is deleted if nobody joins. Shown from the start, also before a word is written.
    var deletesOn: Date? {
        invitationEnd.flatMap {
            Calendar.current.date(byAdding: .day, value: WaitingLetter.daysAfterInvitation, to: $0)
        } ?? letter?.deletesOn
    }

    // MARK: Writing

    /// What the person has typed after `unfinished.start`, on the paper.
    var unfinished: WaitingLetter.Unfinished {
        letter?.unfinished ?? .init(start: .laughAbout)
    }

    var beginning: String? { unfinished.start.map { String(localized: $0.phrase) } }

    var sentenceCount: Int { letter?.sentences.count ?? 0 }

    var isFull: Bool { letter?.isFull ?? false }

    /// Characters the sentence on the paper still has room for.
    var room: Int {
        WaitingLetter.maxSentenceLength - LetterBody.length(unfinished.sentence(beginning))
    }

    /// Returns what the paper holds afterwards, which is less than `text` when that was too long.
    @discardableResult
    func write(_ text: String) -> String {
        let fitting = WaitingLetter.limited(text, from: unfinished.text, after: beginning)
        if fitting != unfinished.text { change { $0.unfinished.text = fitting } }
        return unfinished.text
    }

    /// Another beginning the words on the paper fit after. Nil when there is none.
    var anotherStart: WaitingLetterStart? {
        let next = letter.map { $0.nextStart(for: $0.unfinished.text) } ?? .knewWhen
        return next == unfinished.start ? nil : next
    }

    /// What the person typed stays, since they may only want to change its start.
    func offerAnotherStart() {
        guard let anotherStart else { return }
        change { $0.unfinished.start = anotherStart }
    }

    func useOwnWords() {
        change { $0.unfinished.start = nil }
    }

    /// Puts the sentence on the paper in the envelope and lays out the next beginning.
    @discardableResult
    func putInEnvelope() -> Bool {
        guard unfinished.isStarted, !isFull else { return false }
        let sentence = unfinished.sentence(beginning)
        change {
            $0.sentences.append(.init(id: UUID(), start: $0.unfinished.start, text: sentence))
            $0.unfinished = .init(start: $0.nextStart())
        }
        return true
    }

    func rewrite(_ id: WaitingLetter.Sentence.ID, as text: String) {
        change { letter in
            guard let index = letter.sentences.firstIndex(where: { $0.id == id }) else { return }
            letter.sentences[index].text = WaitingLetter.limited(
                text, from: letter.sentences[index].text, after: nil
            )
        }
    }

    func remove(_ id: WaitingLetter.Sentence.ID) {
        change { $0.sentences.removeAll { $0.id == id } }
    }

    /// Sentences the person emptied while changing them.
    func removeEmptySentences() {
        guard letter?.sentences.contains(where: { LetterBody.trimmed($0.text).isEmpty }) == true else { return }
        change { $0.sentences.removeAll { LetterBody.trimmed($0.text).isEmpty } }
    }

    func deleteLetter() {
        guard let owner = circumstances.owner, let id = letter?.id else { return }
        do {
            try store.update(ownerUserID: owner) { if $0?.id == id { $0 = nil } }
            forgetLetter()
        } catch {
            // Still on the phone, so it stays on screen too.
        }
    }

    private func forgetLetter() {
        letter = nil
        isStored = false
        isUnsaved = false
        delivery = .idle
    }

    /// Makes one change on the phone and shows the result. The first change starts the letter.
    private func change(_ change: (inout WaitingLetter) -> Void) {
        var changed = letter ?? startLetter()
        if case .given = changed.stage { return }
        change(&changed)
        save(changed)
    }

    /// A change that counts only once the phone has it. Without that the letter stays as it was.
    private func decide(_ change: (inout WaitingLetter) -> Void) -> Bool {
        guard var changed = letter else { return false }
        let before = letter
        change(&changed)
        if save(changed) { return true }
        if letter != nil { letter = before }
        return false
    }

    /// Returns false when the phone could not take it. The words then stay in memory and on screen,
    /// and the next change or the next look at the file saves them too.
    @discardableResult
    private func save(_ changed: WaitingLetter) -> Bool {
        guard let owner = circumstances.owner else { return false }
        do {
            let isStored = isStored
            let saved = try store.update(ownerUserID: owner) { stored in
                // Purged since this phone showed it. Nothing brings it back.
                if isStored, stored?.id != changed.id { return }
                stored = changed
            }
            letter = saved
            self.isStored = saved != nil
            isUnsaved = false
            return saved == changed
        } catch {
            letter = changed
            isUnsaved = true
            return false
        }
    }

    private func startLetter() -> WaitingLetter {
        var letter = WaitingLetter(startedAt: now())
        letter.deletesOn = deletesOn
        letter.outlivedEnd = circumstances.ended?.date
        return circumstances.couple.map { letter.offered(to: $0, on: now()) } ?? letter
    }
}

// MARK: - Giving

extension WaitingLetterModel {
    /// The couple whose author may still give the letter. Someone who said "not the right person"
    /// and could not leave yet can still change their mind.
    var coupleToGive: UUID? {
        guard let letter, letter.hasContent, let couple = circumstances.couple else { return nil }
        switch letter.stage {
        case .offered(couple), .kept(from: couple, on: _): return couple
        default: return nil
        }
    }

    /// This couple begins with a letter: it can be given, it was, or the give screen has been up
    /// for it. Asking changes nothing, so the root can ask before the celebration is over.
    var isForCouple: Bool {
        coupleToGive != nil || hasAskedAfterCelebration
            || given.map { $0.couple == circumstances.couple } == true
    }

    /// The send that waits for the server, and the couple it was given to.
    var given: (send: LetterSend, couple: UUID)? {
        guard case let .given(send, couple)? = letter?.stage else { return nil }
        return (send, couple)
    }

    /// The letter was given and a try to send it failed.
    var isNotSent: Bool {
        given != nil && delivery == .failed
    }

    /// The give screen, once, before the celebration opens into Us.
    func askAfterCelebration() -> Bool {
        guard coupleToGive != nil, !hasAskedAfterCelebration else { return false }
        hasAskedAfterCelebration = true
        meetPartner()
        isGiving = true
        return true
    }

    /// The celebration was over before the partner's name came, so nothing has said that they are
    /// here. The card on Us says it, and the give screen the first time it opens from there.
    var greetsPartner: Bool {
        coupleToGive != nil && isPartnerNew && letter?.hasMetPartner != true
    }

    /// The person knows that this partner is here, so nothing greets them any more.
    func meetPartner() {
        if greetsPartner { change { $0.hasMetPartner = true } }
    }

    /// The author saw who joined and tapped Give. The send is saved before it goes out, so a
    /// closed app sends the same letter again and the partner gets it once. False when it could
    /// not be saved, and then nothing goes out.
    func give() -> Bool {
        guard let couple = coupleToGive, let body = letter?.body, LetterBody.canSend(body) else { return false }
        let send = LetterSend(
            id: UUID(),
            content: LetterContent(templateKey: .blank, body: body),
            operations: LetterSendOperations(
                reserve: operations.makeOperation(),
                finalize: operations.makeOperation(),
                send: operations.makeOperation()
            )
        )
        return decide { $0.stage = .given(send, couple: couple) }
    }

    /// Sends a given letter, again and again while it fails, and deletes the phone's copy once the
    /// server has it. The root runs this while the app is open and the couple's keys are.
    func deliver() async {
        for attempt in 0... {
            guard let delay = retryDelay(attempt) else { return }
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return }
            guard let given, given.couple == circumstances.couple else { return }
            if delivery == .idle { delivery = .sending }
            do {
                _ = try await makeGateway().send(given.send, photo: nil, coupleID: given.couple)
                finish(given.send)
                return
            } catch {
                guard !Task.isCancelled else { return }
                // A hiccup sorts itself out before anyone needs to hear of it.
                if attempt >= 2 { delivery = .failed }
            }
        }
    }

    /// The last delay repeats, since the card says that Paeonia keeps trying.
    private func retryDelay(_ attempt: Int) -> Duration? {
        guard attempt >= retryDelays.count else { return retryDelays[attempt] }
        return retryDelays.last.flatMap { $0 > .zero ? $0 : nil }
    }

    /// Sends the letter as a new request. The first one can be refused for good, as when the couple's
    /// keys were replaced or this phone's clock was wrong at the tap.
    func sendAgain() {
        guard let given else { return }
        letter?.stage = .given(WaitingLetter.again(given.send, operations.makeOperation), couple: given.couple)
        if let letter { save(letter) }
        delivery = .sending
        sendRequests += 1
    }

    /// A given letter that Mail shows among the sent ones arrived, though its answer was lost.
    func forgetSent(_ sent: [Letter]) {
        guard let given, sent.contains(where: { $0.id == given.send.id }) else { return }
        finish(given.send)
    }

    private func finish(_ sent: LetterSend) {
        guard given?.send.id == sent.id else { return }
        deleteLetter()
        // A copy that could not be deleted is sent again with the same id, which stores nothing new.
        if letter != nil { delivery = .idle }
    }

    /// "This isn't the right person": leaves the couple and keeps the letter for the next one.
    /// The choice is saved first, because leaving deletes what waited for this couple.
    func leaveWrongPerson() async -> Bool {
        guard let couple = coupleToGive, !isLeaving else { return false }
        isLeaving = true
        defer { isLeaving = false }
        // The promise that it stays on this phone counts from now.
        let deletesOn = Calendar.current.date(byAdding: .day, value: WaitingLetter.daysAfterInvitation, to: now())
        guard decide({
            $0.stage = .kept(from: couple, on: now())
            $0.deletesOn = deletesOn
        }) else { return false }
        invitationEnd = nil
        do {
            _ = try await makePairingService().leaveRelationship(operation: operations.makeOperation())
            return true
        } catch {
            // The server may have ended it anyway, so the letter stays marked as kept.
            return false
        }
    }
}
