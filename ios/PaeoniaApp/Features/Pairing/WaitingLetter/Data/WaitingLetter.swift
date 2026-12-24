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
        /// Its author said that the person who joined was not the right one. The letter outlives
        /// that couple and waits for the next.
        case kept(from: UUID)
    }

    let id: UUID
    let startedAt: Date
    var sentences: [Sentence] = []
    var unfinished = Unfinished(start: .laughAbout)
    /// When the phone deletes it if nobody has joined.
    var deletesOn: Date?
    var stage = Stage.waiting

    init(id: UUID = UUID(), startedAt: Date) {
        self.id = id
        self.startedAt = startedAt
    }

    var isFull: Bool { sentences.count >= Self.maxSentences }

    /// There is something of the person's in it.
    var hasContent: Bool { !sentences.isEmpty || unfinished.isStarted }

    /// The note of the letter the partner gets. What was never put in the envelope stays out.
    var body: String {
        sentences.map { LetterBody.trimmed($0.text) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The next beginning after the one on the paper that no sentence was written from.
    var nextStart: WaitingLetterStart? {
        let all = WaitingLetterStart.allCases
        let used = Set(sentences.compactMap(\.start))
        let current = unfinished.start.flatMap(all.firstIndex) ?? all.count - 1
        return (1...all.count).lazy.map { all[(current + $0) % all.count] }.first { !used.contains($0) }
    }

    static func limited(_ text: String, after beginning: String?) -> String {
        let room = maxSentenceLength - (beginning.map { $0.unicodeScalars.count + 1 } ?? 0)
        var text = text
        while LetterBody.length(text) > room { text.removeLast() }
        return text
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

    /// The letter as it stands now that this person is in `couple`, or in none. `lastEnded` is
    /// when their last relationship ended. Nil deletes it.
    func settled(couple: UUID?, lastEnded: Date?, now: Date) -> WaitingLetter? {
        guard let couple else { return isOver(lastEnded: lastEnded, now: now) ? nil : self }
        var settled = self
        switch stage {
        case .waiting:
            settled.stage = .offered(couple: couple)
        case let .kept(from: wrong):
            if wrong != couple { settled.stage = .offered(couple: couple) }
        case let .offered(met), let .given(_, met):
            if met != couple { return nil }
        }
        return settled
    }

    /// Whether the letter of someone in no couple has outlived its reason.
    private func isOver(lastEnded: Date?, now: Date) -> Bool {
        // A couple that ended since, also one that came and went before this phone saw it.
        let endedSince = lastEnded.map { startedAt < $0 } ?? false
        let ranOut = deletesOn.map { $0 <= now } ?? false
        return switch stage {
        case .waiting: endedSince || ranOut
        case .offered, .given: endedSince
        case .kept: ranOut
        }
    }
}
