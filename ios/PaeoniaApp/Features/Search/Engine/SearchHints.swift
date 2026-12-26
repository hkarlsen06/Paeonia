import Foundation

/// What a search says about the thing besides its words: when it was, who it is from, and what kind
/// of thing it is. People remember those better than the wording.
///
/// A hint never rules anything out. "Jul" also finds a text with the word in it, and a memory of
/// the wrong month still comes up lower down.
package struct SearchHints: Sendable {
    package enum Author: Sendable { case me, partner }

    package enum Trait: Hashable, Sendable {
        case photo, video, voice, letter, memory, question, answer, message, story, storyChain, date
    }

    enum Meaning: Sendable {
        /// The days it may have been, best guess first.
        case time([Range<Date>])
        case author(Author)
        case trait(Trait)
    }

    struct Hint: Sendable {
        /// Which words of the search it reads, by position.
        let words: Range<Int>
        let meaning: Meaning
        /// The words only make sense as this hint, so they are not looked for in texts.
        var isOnlyHint = false
        /// Which of the words to look for in texts: "summer" in "last summer". The first when nil.
        var named: Int?
    }

    let hints: [Hint]
}

/// The people whose names a search may use.
package struct SearchPeople: Sendable {
    let me: [SearchWord]
    let partner: [SearchWord]

    /// Every name each of the two goes by, such as a first name and a nickname.
    package init(me: [String], partner: [String]) {
        self.me = Self.words(me)
        self.partner = Self.words(partner)
    }

    private static func words(_ names: [String]) -> [SearchWord] {
        names.flatMap { SearchTokenizer.tokens(in: $0).map(\.word) }.filter { $0.count > 1 }
    }
}

package struct SearchHintReader: Sendable {
    let people: SearchPeople
    let now: Date
    let calendar: Calendar

    package init(people: SearchPeople, now: Date, calendar: Calendar) {
        self.people = people
        self.now = now
        self.calendar = calendar
    }

    /// `words` as typed and lowercased, since "vår" (spring) and "var" (was) fold to the same word.
    package func hints(in words: [String]) -> SearchHints {
        let folded = words.map { SearchWord($0).text }
        var hints = times(folded, typed: words)
        hints += traits(folded)
        hints += authors(folded, traits: hints)
        return SearchHints(hints: hints)
    }

    // MARK: - Kinds of things

    private static let traitWords: [String: SearchHints.Trait] = {
        let lists: [(SearchHints.Trait, String)] = [
            (.photo, "photo photos picture pictures pic pics image images bilde bildet bilder bildene foto fotoet"),
            (.video, "video videos videoen videoer videoene clip klipp klippet"),
            (.voice, "voice lydmelding lydmeldingen lydmeldinger talemelding talemeldingen "
                + "talemeldinger lydopptak lydklipp audio"),
            (.letter, "letter letters brev brevet brevene"),
            (.memory, "memory memories minne minnet minner minnene"),
            (.question, "question questions sporsmal sporsmalet sporsmalene"),
            (.answer, "answer answers answered svar svaret svarene svarte svarer"),
            (.message, "message messages melding meldingen meldinger meldingene texted chat chatten"),
            (.story, "story stories"),
            (.storyChain, "chain historie historien historier fortelling fortellingen skrivestafett skrivestafetten"),
            (.date, "countdown countdowns nedtelling nedtellingen"),
        ]
        return Dictionary(uniqueKeysWithValues: lists.flatMap { trait, words in
            words.split(separator: " ").map { (String($0), trait) }
        })
    }()

    private func traits(_ words: [String]) -> [SearchHints.Hint] {
        words.indices.compactMap { index in
            guard let trait = Self.traitWords[words[index]] else { return nil }
            // "Voice message" and "voice note" are one thing.
            let isPair = trait == .voice && index + 1 < words.count
                && ["message", "messages", "note", "notes", "memo"].contains(words[index + 1])
            if trait == .message, index > 0, words[index - 1] == "voice" { return nil }
            return SearchHints.Hint(words: index..<(isPair ? index + 2 : index + 1), meaning: .trait(trait))
        }
    }

    // MARK: - People

    private static let mine: Set<String> = ["i", "my", "mine", "jeg", "min", "mitt", "mi"]
    private static let yours: Set<String> = ["you", "your", "yours", "du", "din", "ditt", "dine", "di"]
    private static let telling: Set<String> = [
        "wrote", "write", "written", "said", "say", "sent", "send", "told", "answered", "texted", "posted", "gave",
        "skrev", "skrevet", "skriver", "sa", "sagt", "sendte", "sendt", "fortalte", "svarte", "ga", "postet", "delte",
    ]

    private func authors(_ words: [String], traits: [SearchHints.Hint]) -> [SearchHints.Hint] {
        words.indices.compactMap { index in
            let word = SearchWord(words[index])
            if let author = namedAuthor(word) {
                return SearchHints.Hint(words: index..<index + 1, meaning: .author(author))
            }
            let author: SearchHints.Author
            if Self.mine.contains(words[index]) { author = .me }
            else if Self.yours.contains(words[index]) { author = .partner }
            else { return nil }
            // "My" and "you" are in half of what people type. They say who wrote it only beside a word
            // for writing, or a kind of thing: "you said", "jeg skrev", "my letter".
            let isSaid = words.indices.contains(index + 1) && Self.telling.contains(words[index + 1])
            let beside = [index - 1, index + 1, index + 2].filter(words.indices.contains)
            let tells = beside.contains { position in
                Self.telling.contains(words[position]) || traits.contains { hint in
                    if case .trait = hint.meaning { return hint.words.contains(position) && position > index }
                    return false
                }
            }
            guard tells else { return nil }
            let words = index..<index + (isSaid ? 2 : 1)
            return SearchHints.Hint(words: words, meaning: .author(author), isOnlyHint: true)
        }
    }

    private func namedAuthor(_ word: SearchWord) -> SearchHints.Author? {
        func matches(_ name: SearchWord) -> Bool {
            word == name || (word.count == name.count + 1 && word.bytes.starts(with: name.bytes)
                && word.bytes.last == UInt8(ascii: "s"))
        }
        if people.partner.contains(where: matches) { return .partner }
        if people.me.contains(where: matches) { return .me }
        return nil
    }
}
