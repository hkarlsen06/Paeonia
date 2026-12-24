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
        /// When their last relationship ended.
        var lastEnded: Date?
        /// The app is in front, so a file that was locked can be read again.
        var isActive = true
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
    /// The give screen is up. The root shows it.
    var isGiving = false
    /// The give screen came up after the celebration once, so Continue goes on to Us next time.
    private(set) var hasAskedAfterCelebration = false

    @ObservationIgnored private var circumstances = Circumstances()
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
        retryDelays: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]
            + Array(repeating: .seconds(120), count: 10),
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
            isReady = false
            isGiving = false
            invitationEnd = nil
        }
        if circumstances.couple != self.circumstances.couple { hasAskedAfterCelebration = false }
        self.circumstances = circumstances
        guard let owner = circumstances.owner else { return }
        do {
            let settled = try store.update(ownerUserID: owner) { [now] stored in
                stored = stored?.settled(
                    couple: circumstances.couple, lastEnded: circumstances.lastEnded, now: now()
                )
            }
            // Words that never reached the phone's file, as on a full disk, stay on screen.
            if settled != nil || isStored || letter == nil { letter = settled }
            isStored = settled != nil
            isReady = true
        } catch {
            // The phone is locked or the disk refused. The next look tries again.
            isReady = letter != nil
        }
        if letter == nil { delivery = .idle }
        if coupleToGive == nil { isGiving = false }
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

    func write(_ text: String) {
        let fitting = WaitingLetter.limited(text, after: beginning)
        guard fitting != unfinished.text else { return }
        change { $0.unfinished.text = fitting }
    }

    /// Another beginning. What the person typed stays, since they may only want to change its start.
    func offerAnotherStart() {
        let next = letter.map(\.nextStart) ?? .knewWhen
        change {
            $0.unfinished.start = next
            $0.unfinished.text = Self.refit($0.unfinished)
        }
    }

    func useOwnWords() {
        change { $0.unfinished.start = nil }
    }

    private static func refit(_ unfinished: WaitingLetter.Unfinished) -> String {
        WaitingLetter.limited(unfinished.text, after: unfinished.start.map { String(localized: $0.phrase) })
    }

    /// Puts the sentence on the paper in the envelope and lays out the next beginning.
    @discardableResult
    func putInEnvelope() -> Bool {
        guard unfinished.isStarted, !isFull else { return false }
        let sentence = unfinished.sentence(beginning)
        change {
            $0.sentences.append(.init(id: UUID(), start: $0.unfinished.start, text: sentence))
            $0.unfinished = .init(start: $0.nextStart)
        }
        return true
    }

    func rewrite(_ id: WaitingLetter.Sentence.ID, as text: String) {
        let fitting = WaitingLetter.limited(text, after: nil)
        change { letter in
            guard let index = letter.sentences.firstIndex(where: { $0.id == id }) else { return }
            letter.sentences[index].text = fitting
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
        delivery = .idle
    }

    /// Makes one change on the phone and shows the result. The first change starts the letter.
    /// Returns false when it could not be saved. The words stay on screen, and the next change
    /// saves them too.
    @discardableResult
    private func change(_ change: (inout WaitingLetter) -> Void) -> Bool {
        guard let owner = circumstances.owner else { return false }
        var changed = letter ?? startLetter()
        if case .given = changed.stage { return false }
        change(&changed)
        do {
            let isStored = isStored
            let saved = try store.update(ownerUserID: owner) { stored in
                // Purged since this phone showed it. Nothing brings it back.
                if isStored, stored?.id != changed.id { return }
                stored = changed
            }
            letter = saved
            self.isStored = saved != nil
            return saved == changed
        } catch {
            letter = changed
            return false
        }
    }

    private func startLetter() -> WaitingLetter {
        var letter = WaitingLetter(startedAt: now())
        letter.deletesOn = deletesOn
        if let couple = circumstances.couple { letter.stage = .offered(couple: couple) }
        return letter
    }
}

// MARK: - Giving

extension WaitingLetterModel {
    /// The couple whose author may still give the letter. Someone who said "not the right person"
    /// and could not leave yet can still change their mind.
    var coupleToGive: UUID? {
        guard let letter, letter.hasContent, let couple = circumstances.couple else { return nil }
        switch letter.stage {
        case .offered(couple), .kept(from: couple): return couple
        default: return nil
        }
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
        isGiving = true
        return true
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
        let before = letter
        guard change({ $0.stage = .given(send, couple: couple) }) else {
            letter = before
            return false
        }
        return true
    }

    /// Sends a given letter, again and again while it fails, and deletes the phone's copy once the
    /// server has it. The root runs this while the couple's keys are open.
    func deliver() async {
        for (attempt, delay) in retryDelays.enumerated() {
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

    func sendAgain() {
        delivery = .sending
        sendRequests += 1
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
        guard change({ $0.stage = .kept(from: couple) }) else { return false }
        do {
            _ = try await makePairingService().leaveRelationship(operation: operations.makeOperation())
            return true
        } catch {
            // The server may have ended it anyway, so the letter stays marked as kept.
            return false
        }
    }
}
