import Foundation

extension ThreadChatProjection {
    private struct SortEntry {
        let placed: PlacedRow
        let date: Date
        let isResult: Bool
        let tieKey: String
    }

    static func mergeGameResults(into rows: [PlacedRow], input: Input) -> [PlacedRow] {
        var placed = rows
        placed += input.gameResults.map { card in
            placedRow(
                decoration(gameResultRowID(card.reference.id), .gameResult(card, part: .heading),
                    at: card.reference.finishedAt),
                userName: input.partnerName, redrawKey: card)
        }
        let resultKeys = Dictionary(input.gameResults.map { (gameResultRowID($0.reference.id), $0.reference.key) },
            uniquingKeysWith: { first, _ in first })
        var keyed = placed.map { item -> SortEntry in
            if let resultKey = resultKeys[item.row.id] {
                return SortEntry(placed: item, date: item.row.createdAt, isResult: true, tieKey: resultKey)
            }
            let tieKey = item.row.message?.id.uuidString.lowercased() ?? item.row.id
            return SortEntry(placed: item, date: item.row.createdAt, isResult: false, tieKey: tieKey)
        }
        keyed.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            // "message" < "result" -> false < true
            if $0.isResult != $1.isResult { return !$0.isResult }
            return $0.tieKey < $1.tieKey
        }
        return foldingResultRuns(keyed.map(\.placed), input: input)
    }

    /// A game's score can change without changing anything in the run heading.
    private struct RunRedrawKey: Hashable {
        let games: [GameChatResultReference]
        let isExpanded: Bool
    }

    /// Two or more finished games with nothing between them fold into one run row, which
    /// lists them when opened. The list starts each day with `Calendar.current`, so a run
    /// never crosses a day line.
    private static func foldingResultRuns(_ rows: [PlacedRow], input: Input) -> [PlacedRow] {
        var folded: [PlacedRow] = []
        var run: [(placed: PlacedRow, card: GameChatResultCard)] = []
        func endRun() {
            defer { run = [] }
            if run.count > 1, let first = run.first {
                let cards = run.map(\.card)
                let isExpanded = cards.contains {
                    $0.isExpanded || input.expandedGameRunIDs.contains($0.reference.id)
                }
                let group = GameChatResultRun(results: cards, isExpanded: isExpanded)
                let key = RunRedrawKey(games: cards.map(\.reference), isExpanded: isExpanded)
                folded.append(placedRow(
                    decoration(gameRunRowID(group.id), .gameResultRun(group), at: first.placed.row.createdAt),
                    userName: first.placed.userName, redrawKey: key))
                guard isExpanded else { return }
            }
            // Keep each heading in its own cell. The inverted table can move the heading
            // with the preceding messages while it reveals the score below it.
            for (heading, card) in run {
                folded.append(heading)
                guard card.showsDetails else { continue }
                let id = gameDetailsRowID(for: heading.row.id)
                folded.append(placedRow(
                    decoration(id, .gameResult(card, part: .details), at: heading.row.createdAt),
                    userName: heading.userName, redrawKey: card))
            }
        }
        for placed in rows {
            guard case let .gameResult(card, _) = placed.row.kind else {
                endRun()
                folded.append(placed)
                continue
            }
            if let last = run.last,
                !Calendar.current.isDate(last.placed.row.createdAt, inSameDayAs: placed.row.createdAt) {
                endRun()
            }
            run.append((placed, card))
        }
        endRun()
        return folded
    }
}
