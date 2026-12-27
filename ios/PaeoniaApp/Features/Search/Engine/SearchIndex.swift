import Accelerate
import Foundation

/// One thing a search can find.
package struct SearchEntry: Sendable {
    package struct Field: Sendable {
        let text: String
        /// 1 for the thing's own words. Less for what only surrounds it, such as the question above
        /// an answer.
        let weight: Float

        package init(_ text: String, weight: Float = 1) {
            self.text = text
            self.weight = weight
        }
    }

    let fields: [Field]
    let traits: Set<SearchHints.Trait>
    let author: SearchHints.Author?
    package let date: Date?
    /// The conversation it is part of. Entries of one conversation come in the order they were
    /// written, so what stands around a message can speak for it.
    let conversation: Int?

    package init(
        fields: [Field], traits: Set<SearchHints.Trait>, author: SearchHints.Author? = nil, date: Date?,
        conversation: Int? = nil
    ) {
        self.fields = fields
        self.traits = traits
        self.author = author
        self.date = date
        self.conversation = conversation
    }
}

/// A found entry, by its place in the array the index was built from.
package struct SearchHit: Sendable {
    package let entry: Int
    /// How much of what was asked for it has, weighted by how telling each part is. 1 is all of it.
    package let score: Float
    /// Every word of the search is in it, as typed, in another form or in the other language.
    package let hasEveryWord: Bool
    /// The words of its texts that matched, for marking them.
    package let words: Set<SearchWord>
}

package struct SearchTuning: Sendable {
    package var stem: Float = 0.92
    package var prefix: Float = 0.9
    package var ending: Float = 0.8
    package var inside: Float = 0.55
    package var part: Float = 0.45
    package var typo: Float = 0.85
    package var typoOfKnownWord: Float = 0.2
    package var meaningFloor: Float = 0.35
    package var meaning: Float = 0.9
    package var stopword: Float = 0.03
    package var rarityShare: Float = 0.4
    package var timeWeight: Float = 0.75
    package var authorWeight: Float = 0.2
    package var traitWeight: Float = 0.65
    package var neighbour: Float = 0.15
    package var recency: Float = 0.02
    package var lengthPenalty: Float = 0.06
    package var cutoff: Float = 0.25
    package var cutoffOfBest: Float = 0.6
    package init() {}
}

/// Everything a search looks through, taken apart once so that each letter typed only has to score.
/// It lives in memory while Search is open and is never written anywhere.
package final class SearchIndex: Sendable {
    private struct Posting {
        let entry: Int32
        let weight: Float
    }

    private struct Term {
        let word: SearchWord
        /// As the first text that has it spells it.
        let spelling: String
        let stem: SearchWord
        let isCommon: Bool
        var postings: [Posting] = []
    }

    private let entries: [SearchEntry]
    private let terms: [Term]
    private let termsByWord: [SearchWord: Int]
    private let meanings: SearchMeanings?
    /// One row per term, zero where the word's meaning is not known, then one for each other meaning.
    private let termVectors: [Float]
    /// Which term each of the rows after the first ones is another meaning of.
    private let otherMeanings: [Int]
    private let entryLengths: [Float]
    private let dimensions: Int

    package init(_ entries: [SearchEntry], meanings: SearchMeanings?) {
        self.entries = entries
        self.meanings = meanings
        dimensions = meanings?.dimensions ?? 0
        var terms: [Term] = []
        var byWord: [SearchWord: Int] = [:]
        var lengths: [Float] = []
        for (number, entry) in entries.enumerated() {
            var best: [Int: Float] = [:]
            var length: Float = 0
            for field in entry.fields {
                for token in SearchTokenizer.tokens(in: field.text) {
                    let term = byWord[token.word] ?? {
                        terms.append(Term(
                            word: token.word, spelling: token.spelling, stem: SearchStem.stem(token.word),
                            isCommon: QueryWord.common.contains(token.word.text)
                        ))
                        byWord[token.word] = terms.count - 1
                        return terms.count - 1
                    }()
                    best[term] = max(best[term] ?? 0, field.weight)
                    if field.weight >= 1 { length += 1 }
                }
            }
            for (term, weight) in best { terms[term].postings.append(Posting(entry: Int32(number), weight: weight)) }
            lengths.append(length)
        }
        self.terms = terms
        termsByWord = byWord
        entryLengths = lengths

        (termVectors, otherMeanings) = meanings.map { Self.vectors(of: terms, $0) } ?? ([], [])
    }

    private static func vectors(of terms: [Term], _ meanings: SearchMeanings) -> (vectors: [Float], others: [Int]) {
        let dimensions = meanings.dimensions
        var vectors = [Float](repeating: 0, count: terms.count * dimensions)
        var others: [Int] = []
        for (index, term) in terms.enumerated() where !term.isCommon {
            guard let entry = meanings.meaning(of: term.spelling) else { continue }
            vectors.replaceSubrange(index * dimensions..<(index + 1) * dimensions, with: entry.vector)
            for other in entry.others {
                vectors += other
                others.append(index)
            }
        }
        return (vectors, others)
    }
}

// MARK: - Searching

package extension SearchIndex {
    /// The best matches first. `isTyping` is true while the last word may be unfinished.
    func search(
        _ text: String, hints reader: SearchHintReader, isTyping: Bool = true, tuning: SearchTuning = .init()
    ) -> [SearchHit] {
        let tokens = Array(SearchTokenizer.tokens(in: text).prefix(12))
        guard !tokens.isEmpty else { return [] }
        let hints = reader.hints(in: tokens.map { text[$0.range].lowercased() })
        var scorer = Scorer(entryCount: entries.count)
        let hinted = Set(hints.hints.filter(\.isOnlyHint).flatMap(\.words))

        let queries = tokens.enumerated().map { position, token in
            QueryWord(token, meanings: meanings, isUnfinished: position == tokens.count - 1 && isTyping)
        }
        for (position, query) in queries.enumerated() where !hinted.contains(position) {
            let hint = hints.hints.first { !$0.isOnlyHint && $0.words.contains(position) }
            if let hint, position != hint.named ?? hint.words.lowerBound { continue }
            let found = termQualities(for: query, byMeaning: hint == nil, tuning)
            let weight = max(weight(of: query, found: found, tuning), hint.map { hintWeight($0, tuning) } ?? 0)
            scorer.begin(weight: weight, isContent: hint == nil && !query.isCommon)
            for (term, quality) in found {
                for posting in terms[term].postings {
                    let entry = Int(posting.entry)
                    let score = quality * posting.weight * lengthFactor(entry, quality, tuning)
                    scorer.add(entry, score, term: quality >= Self.markedQuality ? term : nil)
                }
            }
            if let hint { apply(hint, to: &scorer) }
            scorer.end()
        }
        for hint in hints.hints where hint.isOnlyHint {
            scorer.begin(weight: hintWeight(hint, tuning), isContent: false)
            apply(hint, to: &scorer)
            scorer.end()
        }
        return finish(scorer, tuning)
    }

    private func finish(_ scorer: Scorer, _ tuning: SearchTuning) -> [SearchHit] {
        guard scorer.total > 0 else { return [] }
        let own = scorer.scores.map { $0 / scorer.total }
        let scores = own.indices.map { own[$0] + tuning.neighbour * bestNeighbour(of: $0, own) * min(1, own[$0] * 2) }
        let best = scores.max() ?? 0
        let floor = max(tuning.cutoff, best * tuning.cutoffOfBest)
        let newest = entries.compactMap(\.date).max() ?? .distantPast
        return scores.indices.filter { scores[$0] >= floor && scorer.scores[$0] > 0 }
            .map { entry -> (hit: SearchHit, order: Float) in
                let age = entries[entry].date.map { Float(max(0, newest.timeIntervalSince($0)) / 31_536_000) } ?? 5
                let hit = SearchHit(
                    entry: entry, score: scores[entry],
                    // "Photos from October" has only hints, and an entry that fits them all has what was asked for.
                    hasEveryWord: scorer.contentWords > 0
                        ? scorer.fullWords[entry] == scorer.contentWords : own[entry] >= 0.7,
                    words: Set((scorer.matches[entry] ?? []).map { terms[$0].word })
                )
                return (hit, scores[entry] + tuning.recency / (1 + age))
            }
            .sorted { ($0.order, $1.hit.entry) > ($1.order, $0.hit.entry) }
            .map(\.hit)
    }

    /// The best score among the messages right around this one, which often say what it is about.
    private func bestNeighbour(of entry: Int, _ scores: [Float]) -> Float {
        guard scores[entry] > 0, let conversation = entries[entry].conversation, let date = entries[entry].date
        else { return 0 }
        var best: Float = 0
        for other in [entry - 2, entry - 1, entry + 1, entry + 2] where scores.indices.contains(other) {
            guard entries[other].conversation == conversation, let time = entries[other].date,
                  abs(time.timeIntervalSince(date)) < 3_600 else { continue }
            best = max(best, scores[other])
        }
        return best
    }

    /// A long letter has a word close to anything, so a loose match counts for less in it.
    private func lengthFactor(_ entry: Int, _ quality: Float, _ tuning: SearchTuning) -> Float {
        guard quality < 0.9 else { return 1 }
        return 1 / (1 + tuning.lengthPenalty * max(0, log2(max(1, entryLengths[entry]) / 8)))
    }

    /// A looser fit than this helps the ranking, but marked in a text it looks like a mistake.
    private static let markedQuality: Float = 0.45

    // MARK: Hints

    private func hintWeight(_ hint: SearchHints.Hint, _ tuning: SearchTuning) -> Float {
        switch hint.meaning {
        case .time: tuning.timeWeight
        case .author: tuning.authorWeight
        case .trait: tuning.traitWeight
        }
    }

    private func apply(_ hint: SearchHints.Hint, to scorer: inout Scorer) {
        for (number, entry) in entries.enumerated() {
            let fit: Float = switch hint.meaning {
            // A name alone is more often about the person than by them.
            case let .author(author): entry.author == author ? (hint.isOnlyHint ? 1 : 0.7) : 0
            case let .trait(trait): entry.traits.contains(trait) ? 1 : 0
            case let .time(ranges): Self.fit(entry.date, ranges)
            }
            if fit > 0 { scorer.add(number, fit, term: nil) }
        }
    }

    /// 1 inside the best guess, less in the guesses after it, and falling to nothing within about the
    /// length of the range outside it, because people misplace things by that much.
    private static func fit(_ date: Date?, _ ranges: [Range<Date>]) -> Float {
        guard let date else { return 0 }
        var best: Float = 0
        for (guess, range) in ranges.enumerated() {
            let certainty: Float = guess == 0 ? 1 : 0.75 - 0.1 * Float(guess)
            let distance = max(range.lowerBound.timeIntervalSince(date), date.timeIntervalSince(range.upperBound), 0)
            let slack = max(3 * 86_400, range.upperBound.timeIntervalSince(range.lowerBound) * 0.6)
            best = max(best, certainty * (range.contains(date) ? 1 : 0.6 * Float(max(0, 1 - distance / slack))))
        }
        return best
    }

    // MARK: Words

    /// How telling a word is: how few things have it, blended with how rare it is in the language.
    private func weight(of query: QueryWord, found: [Int: Float], _ tuning: SearchTuning) -> Float {
        if query.isCommon { return tuning.stopword }
        var holders = 0
        for (term, quality) in found where quality >= 0.78 { holders += terms[term].postings.count }
        let rarity = log(1 + Float(entries.count) / Float(1 + holders)) / log(1 + Float(max(2, entries.count)))
        let share = tuning.rarityShare
        return max(0.25, share * rarity + (1 - share) * (query.meaning?.weight ?? 1))
    }

    /// The words of the texts that the typed word may mean, with how well each fits. A word that is a
    /// hint too, such as "photos", is found by its hint, so in texts only its spelling counts.
    private func termQualities(for query: QueryWord, byMeaning: Bool, _ tuning: SearchTuning) -> [Int: Float] {
        var found: [Int: Float] = [:]
        let isKnown = termsByWord[query.word] != nil || query.isInTable
        var closest: (term: Int, quality: Float)?
        for (index, term) in terms.enumerated() where !term.isCommon || term.word == query.word {
            let quality = query.spellingFit(with: term.word, stem: term.stem, isKnown: isKnown, tuning)
            guard quality > 0 else { continue }
            found[index] = quality
            if quality > closest?.quality ?? 0 { closest = (index, quality) }
        }
        guard byMeaning, dimensions > 0, !query.isCommon else { return found }
        var vectors = query.meaning.map { [$0.vector] + $0.others } ?? []
        var certainty: Float = 1
        if !isKnown, let closest, closest.quality > 0.6 {
            // A word nobody knows is a slip, and means what the word it is closest to means.
            vectors = [Array(termVectors[closest.term * dimensions..<(closest.term + 1) * dimensions])]
            certainty = closest.quality
        }
        for vector in vectors {
            let similar = product(termVectors, rows: terms.count + otherMeanings.count, vector)
            for (row, cosine) in similar.enumerated() where cosine > tuning.meaningFloor {
                let index = row < terms.count ? row : otherMeanings[row - terms.count]
                let quality = tuning.meaning * cosine * certainty
                if quality > found[index] ?? 0 { found[index] = quality }
            }
        }
        return found
    }

    private func product(_ matrix: [Float], rows: Int, _ vector: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: rows)
        guard rows > 0, dimensions > 0 else { return result }
        vDSP_mmul(matrix, 1, vector, 1, &result, 1, vDSP_Length(rows), 1, vDSP_Length(dimensions))
        return result
    }
}

/// Adds up what each entry has of a search, one word or hint at a time.
private struct Scorer {
    private(set) var scores: [Float]
    private(set) var fullWords: [Int]
    private(set) var matches: [Int: Set<Int>] = [:]
    private(set) var total: Float = 0
    private(set) var contentWords = 0
    private var current: [Float]
    private var currentTerm: [Int32]
    private var touched: [Int] = []
    private var weight: Float = 0
    private var isContent = false

    init(entryCount: Int) {
        scores = Array(repeating: 0, count: entryCount)
        fullWords = Array(repeating: 0, count: entryCount)
        current = scores
        currentTerm = Array(repeating: -1, count: entryCount)
    }

    mutating func begin(weight: Float, isContent: Bool) {
        self.weight = weight
        self.isContent = isContent
        total += weight
        if isContent { contentWords += 1 }
    }

    /// Only the best match of a word counts, however often the entry has it.
    mutating func add(_ entry: Int, _ quality: Float, term: Int?) {
        if current[entry] == 0 { touched.append(entry) }
        guard quality > current[entry] else { return }
        current[entry] = quality
        currentTerm[entry] = Int32(term ?? -1)
    }

    mutating func end() {
        for entry in touched {
            scores[entry] += weight * current[entry]
            if isContent, current[entry] >= 0.7 { fullWords[entry] += 1 }
            if currentTerm[entry] >= 0 {
                matches[entry, default: []].insert(Int(currentTerm[entry]))
            }
            current[entry] = 0
            currentTerm[entry] = -1
        }
        touched.removeAll(keepingCapacity: true)
    }
}
