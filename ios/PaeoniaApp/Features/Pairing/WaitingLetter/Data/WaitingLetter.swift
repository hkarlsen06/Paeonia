import Foundation

/// The letter someone writes one sentence at a time while they wait for their partner to join.
/// It exists only on this phone (`WaitingLetterStore`) until its author has seen who joined and
/// taps to give it. Then it goes out as an ordinary letter, which every released app can open.
nonisolated struct WaitingLetter: Codable, Equatable, Sendable {
    /// Ten full sentences fit in one letter's note (`LetterBody.maxLength`), blank lines included.
    static let maxSentences = 10
    static let maxSentenceLength = 190
    /// How long the letter outlives an invitation nobody used.
    static let daysAfterInvitation = 30

    struct Sentence: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        /// The beginning it was written from, so the same one is not offered again.
        var start: WaitingLetterStart?
        /// The whole sentence as the partner reads it.
        var text: String
    }

    /// The sentence on the paper, not in the envelope yet.
    struct Unfinished: Codable, Equatable, Sendable {
        /// Nil when the person writes the whole sentence.
        var start: WaitingLetterStart?
        var text = ""

        var isStarted: Bool { !LetterBody.trimmed(text).isEmpty }

        /// `beginning` is `start` in the person's language.
        func sentence(_ beginning: String?) -> String {
            [beginning, LetterBody.trimmed(text)].compactMap(\.self).joined(separator: " ")
        }
    }

    enum Stage: Codable, Equatable, Sendable {
        /// Nobody has joined.
        case waiting
        /// This couple formed while the letter lay here, and its author has not given it.
        case offered(couple: UUID)
        /// Its author tapped Give. The same send is repeated until the server has it.
        case given(LetterSend, couple: UUID)
        /// Its author said on `date` that the person who joined was not the right one. The letter
        /// outlives that couple and waits for the next.
        case kept(from: UUID, on: Date)
    }

    let id: UUID
    let startedAt: Date
    /// The end of a relationship that the letter does not belong to, as the server dated it. Without
    /// one, `startedAt` tells an older end from a newer one.
    var outlivedEnd: Date?
    var sentences: [Sentence] = []
    var unfinished = Unfinished(start: .laughAbout)
    /// When the phone deletes it if nobody has joined.
    var deletesOn: Date?
    /// When this phone saw who joined.
    var offeredOn: Date?
    /// A screen has told its author that this partner is here. Nil until then.
    var hasMetPartner: Bool?
    var stage = Stage.waiting

    init(id: UUID = UUID(), startedAt: Date) {
        self.id = id
        self.startedAt = startedAt
    }

    /// The same letter as a new request. The server stores one letter for each id, so the partner
    /// gets it once, whichever request arrives.
    static func again(_ send: LetterSend, _ makeOperation: () -> SyncClientOperation) -> LetterSend {
        LetterSend(id: send.id, content: send.content, operations: LetterSendOperations(
            reserve: makeOperation(), finalize: makeOperation(), send: makeOperation()
        ))
    }

    var isFull: Bool { sentences.count >= Self.maxSentences }

    /// There is something of the person's in it.
    var hasContent: Bool { !sentences.isEmpty || unfinished.isStarted }

    /// The note of the letter the partner gets. What was never put in the envelope stays out.
    var body: String {
        sentences.map { LetterBody.trimmed($0.text) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The next beginning after the one on the paper that no sentence was written from and that
    /// leaves room for `words`. The one on the paper comes last.
    func nextStart(for words: String = "") -> WaitingLetterStart? {
        let all = WaitingLetterStart.allCases
        let used = Set(sentences.compactMap(\.start))
        let current = unfinished.start.flatMap(all.firstIndex) ?? all.count - 1
        return (1...all.count).lazy.map { all[(current + $0) % all.count] }.first {
            !used.contains($0) && LetterBody.length(words) <= Self.room(after: String(localized: $0.phrase))
        }
    }

    static func room(after beginning: String?) -> Int {
        maxSentenceLength - (beginning.map { $0.unicodeScalars.count + 1 } ?? 0)
    }

    /// `text` cut to the room a sentence has after `beginning`, on one line. What is too much goes
    /// from what was just written into `old`, so a word added in the middle never costs the last one.
    static func limited(_ text: String, from old: String = "", after beginning: String?) -> String {
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let room = room(after: beginning)
        guard LetterBody.length(text) > room else { return text }
        let before = zip(text, old).prefix { $0 == $1 }.count
        let after = zip(text.dropFirst(before).reversed(), old.dropFirst(before).reversed()).prefix { $0 == $1 }.count
        var added = text.dropFirst(before).dropLast(after)
        var words = text
        while !added.isEmpty, LetterBody.length(words) > room {
            added.removeLast()
            words = "\(text.prefix(before))\(added)\(text.suffix(after))"
        }
        return words
    }
}

nonisolated extension WaitingLetter {
    /// Whether the end of a couple takes the letter with it. A letter that waited for that couple
    /// must never reach the next one, unless its author said the wrong person had joined.
    var endsWithCouple: Bool {
        switch stage {
        case .offered, .given: true
        case .waiting, .kept: false
        }
    }

    /// The letter as it stands now that this person is in `couple`, or in none. `ended` is their
    /// last relationship, once it has ended. Nil deletes it.
    func settled(couple: UUID?, ended: Ended?, now: Date) -> WaitingLetter? {
        guard let couple else {
            if isOver(ended: ended, now: now) { return nil }
            var letter = self
            if case .kept = stage { letter.outlivedEnd = ended?.date ?? outlivedEnd }
            return letter
        }
        switch stage {
        case .kept(from: couple, on: _): return self
        case .waiting, .kept: return offered(to: couple, on: now)
        case let .offered(met), let .given(_, met): return met == couple ? self : nil
        }
    }

    /// A relationship the server says has ended.
    struct Ended: Equatable, Sendable {
        let couple: UUID
        var date: Date?
    }

    func offered(to couple: UUID, on date: Date) -> WaitingLetter {
        var letter = self
        letter.stage = .offered(couple: couple)
        letter.offeredOn = date
        letter.hasMetPartner = nil
        return letter
    }

    /// Whether the letter of someone in no couple has outlived its reason.
    private func isOver(ended: Ended?, now: Date) -> Bool {
        // A couple that ended since, also one that came and went before this phone saw it.
        let endedSince = ended?.date.map { $0 > outlivedEnd ?? startedAt } ?? false
        let ranOut = deletesOn.map { $0 <= now } ?? false
        return switch stage {
        case .waiting: endedSince || ranOut
        case let .offered(met), let .given(_, met): endedSince || ended?.couple == met
        // Leaving failed that day, and the couple stayed together until an ordinary end.
        case let .kept(from: wrong, on: day):
            ranOut || ended.map { $0.couple == wrong && ($0.date ?? day) > day.addingTimeInterval(86_400) } ?? false
        }
    }

    /// Whether the partner joined on `date` or the day before. The letter then has a card of its own
    /// on Us, and the give screen has a way out for the wrong person.
    func isPartnerNew(on date: Date, calendar: Calendar = .current) -> Bool {
        guard let offeredOn else { return false }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: offeredOn), to: calendar.startOfDay(for: date)
        ).day ?? 0
        return days < 2
    }

    /// Whether the couple is so new that a purge can come from what this phone saved before the
    /// pairing. The server tells of an ended couple for 30 days, so `settled` hears of a real end.
    func waitsForServer(on date: Date) -> Bool {
        guard let offeredOn else { return false }
        return date < offeredOn.addingTimeInterval(30 * 86_400)
    }
}
