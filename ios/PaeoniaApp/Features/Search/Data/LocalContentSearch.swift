import Foundation

/// Search over everything the phone holds: memories (title, notes and place), story captions,
/// questions, answers, chat messages and Story Chain stories. It runs on the phone only, so it
/// works offline and what the person types never leaves the phone.
///
/// It follows what the screens show:
/// - A partner's answer appears only when the phone was allowed to read it.
/// - A question, an answer or a question's message appears only when the question's page can
///   open, which needs a round where both partners answered.
/// - A message on a memory or a story appears only while that memory or story is on the phone.
/// - Messages taken back, still sending or failed, and calls never appear.
nonisolated enum LocalContentSearch {
    /// The most results of one kind.
    static let limitPerKind = 60

    static func search(_ query: SearchQuery, in content: SearchLocalContent) -> [SearchResult] {
        guard query.isSearchable, !Task.isCancelled else { return [] }
        var all: [SearchResult] = []
        all += memoryResults(query, memories: content.memories)
        if Task.isCancelled { return [] }
        all += storyResults(query, stories: content.stories)
        if Task.isCancelled { return [] }
        all += questionResults(query, in: content)
        if Task.isCancelled { return [] }
        all += answerResults(query, in: content)
        if Task.isCancelled { return [] }
        all += messageResults(query, in: content)
        if Task.isCancelled { return [] }
        all += storyChainResults(query, stories: content.storyChain)
        return all
    }

    /// The newest `limitPerKind` results.
    static func newest(_ results: [SearchResult]) -> [SearchResult] {
        Array(results.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(limitPerKind))
    }

    private static func memoryResults(_ query: SearchQuery, memories: [MemoryRecord]) -> [SearchResult] {
        let matches = memories.compactMap { record -> SearchResult? in
            let memory = record.snapshot
            let notes = [memory.ownNote, memory.partnerNote]
                .compactMap { $0?.isVisible == true ? $0?.body : nil }
                .filter { !$0.isEmpty }
            let place = memory.place?.nameAndCity
            let parts = [memory.title].compactMap(\.self) + notes + [place].compactMap(\.self)
            guard SearchText.containsEveryWord(query.words, in: parts.joined(separator: "\n")) else { return nil }

            // The line under the title is the note or place that matched, else the first note.
            let detailSource = (notes + [place].compactMap(\.self))
                .first { text in query.words.contains { SearchText.containsEveryWord([$0], in: text) } }
                ?? notes.first
            let day = MemoryTimeline.parseLocalDate(memory.memoryDate)
            return SearchResult(
                kind: .memory,
                key: memory.memoryID,
                title: memory.title,
                detail: detailSource.map { SearchText.snippet(of: $0, words: query.words) },
                label: memory.place?.shortName,
                date: day ?? memory.createdAt,
                dateIsCalendarDay: day != nil,
                media: memory.firstPhotoAssetID.map(MediaReference.photo),
                mediaContext: memory.firstPhoto?.mediaContext ?? .init(.memory),
                destination: .memory(memory.memoryID)
            )
        }
        return newest(matches)
    }

    private static func storyResults(_ query: SearchQuery, stories: [Story]) -> [SearchResult] {
        let matches = stories.filter { story in
            story.caption.map { SearchText.containsEveryWord(query.words, in: $0) } ?? false
        }
        return matches
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(limitPerKind)
            .map { story in
                SearchResult(
                    kind: .story,
                    key: story.id,
                    title: story.caption.map { SearchText.snippet(of: $0, words: query.words) },
                    authorUserID: story.authorUserID,
                    date: story.createdAt,
                    media: story.media, mediaContext: story.mediaContext,
                    destination: .story(story.id)
                )
            }
    }
}
