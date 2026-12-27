import Foundation

/// A photo or video picked for the draft. The id stays the same for the life of the item,
/// so comparing drafts and keying thumbnails never has to compare the bytes.
struct MemoryDraftMedia: Identifiable, Equatable, Sendable {
    enum Content: Sendable {
        case photo(Data)
        /// A video ready to send. Its file stays in `videoDirectoryURL()` until the memory
        /// is saved or the draft is thrown away, and never goes into the draft's JSON.
        case video(PreparedVideo)
        /// A photo with its moving part, from a call. The clip's file waits in
        /// `videoDirectoryURL()` like a video's.
        case livePhoto(Data, motion: PreparedVideo)
    }

    let id: UUID
    let content: Content
    var accessibilityText: String = ""

    init(id: UUID = UUID(), content: Content, accessibilityText: String = "") {
        self.id = id
        self.content = content
        self.accessibilityText = accessibilityText
    }

    static func photos(_ data: [Data]) -> [Self] {
        data.map { Self(content: .photo($0)) }
    }

    var photoData: Data? {
        switch content {
        case let .photo(data), let .livePhoto(data, _): data
        case .video: nil
        }
    }

    var video: PreparedVideo? {
        if case .video(let video) = content { video } else { nil }
    }

    var motion: PreparedVideo? {
        if case let .livePhoto(_, motion) = content { motion } else { nil }
    }

    /// Description edits must also trigger draft persistence.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.accessibilityText == rhs.accessibilityText
    }

    /// Where picked videos wait. The privacy purge deletes the whole outgoing folder.
    nonisolated static func videoDirectoryURL() -> URL {
        PreparedVideo.outgoingMediaDirectoryURL().appendingPathComponent("memories", isDirectory: true)
    }

    /// Deletes the files of the videos in `media`, once they are sent or thrown away.
    static func deleteVideoFiles(of media: [Self]) {
        for video in media.compactMap({ $0.video ?? $0.motion }) {
            try? FileManager.default.removeItem(at: video.fileURL)
        }
    }
}

/// The in-progress contents of the new-memory form. Held by the memories view model and
/// saved on the device, not by the sheet, so dismissing the sheet (including an
/// accidental swipe-down while reaching for the keyboard) keeps the work. Reopening
/// restores it; a successful save (or a deliberate Cancel) resets it.
struct MemoryDraft: Equatable {
    /// Which draft this is while Paeonia runs. It stays while the person changes the draft, and the
    /// next draft has another one, so a pick that loads late can tell them apart. It isn't saved.
    var id = UUID()
    var existingDescriptions: [UUID: String] = [:]
    var title: String = ""
    var date: Date = Date()
    var note: String = ""
    var media: [MemoryDraftMedia] = []
    var place: MemoryPlace?
    var visitID: UUID?
    /// The person picked `date`, or a visit gave it. Until then it follows the pictures (`PhotoDay`).
    var isDateChosen = false

    var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && media.isEmpty
            && place == nil
    }

    /// The written parts, for copying out when the memory can no longer be saved.
    var copyableText: String {
        ([title, note] + media.map(\.accessibilityText) + Array(existingDescriptions.values))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

extension MemoryDraft {
    /// Fields the person left alone follow the saved copy when an edit partly succeeds.
    /// Otherwise a retry against the new baseline would overwrite a partner's change.
    mutating func rebaseUntouchedFields(from base: MemoryRecord, to saved: MemoryRecord) {
        if title.trimmingCharacters(in: .whitespacesAndNewlines) == (base.snapshot.title ?? "") {
            title = saved.snapshot.title ?? ""
        }
        if MemoryTimeline.localDateString(for: date) == base.snapshot.memoryDate {
            date = MemoryTimeline.pickerDate(forLocalDate: saved.snapshot.memoryDate) ?? date
        }
        if note.trimmingCharacters(in: .whitespacesAndNewlines) == (base.snapshot.ownNote?.visibleBody ?? "") {
            note = saved.snapshot.ownNote?.visibleBody ?? ""
        }
        if place == base.snapshot.place { place = saved.snapshot.place }
    }

    var hasWords: Bool {
        title.trimmedNonEmpty != nil || note.trimmedNonEmpty != nil
    }

    var isNoteTooLong: Bool {
        MemoryDataService.isOverLimit(note, MemoryDataService.noteCharacterLimit)
    }

    /// Whether a new memory holds the words it needs: a title, and a note when it has no photos.
    var hasRequiredWords: Bool {
        missingWords == nil && !isNoteTooLong && media.allSatisfy { !PhotoDescription.isTooLong($0.accessibilityText) }
    }

    var missingWords: LocalizedStringResource? {
        let needsNote = media.isEmpty && note.trimmedNonEmpty == nil
        guard title.trimmedNonEmpty == nil else { return needsNote ? .memoriesEditorNeedsNote : nil }
        return needsNote ? .memoriesEditorNeedsTitleAndNote : .memoriesEditorNeedsTitle
    }

    /// The day this memory is saved on. A draft from a time zone ahead can lie on tomorrow here.
    var day: Date { min(date, Date()) }

    /// Adds a photo taken with the camera button, and what the person wrote about it, after
    /// what this draft already holds. A second title goes into the note, so no words are lost.
    mutating func add(_ other: MemoryDraft) {
        guard !isEmpty else {
            let id = id
            self = other
            self.id = id
            return
        }
        media += other.media
        place = place ?? other.place
        var words = [note, other.title, other.note]
        if title.trimmedNonEmpty == nil {
            title = other.title
            words.remove(at: 1)
        }
        note = words.compactMap(\.trimmedNonEmpty).joined(separator: "\n\n")
    }

    func visitLink(forCardOf cardVisitID: UUID?) -> UUID? {
        cardVisitID != nil && visitID == cardVisitID ? cardVisitID : nil
    }

    /// Moves the form for `base` onto the memory it joined. A call's memory takes the joined
    /// memory's title, date and place where the person changed none, and their note goes after
    /// their note from before the join. Returns whether the form's title moved into the note.
    mutating func follow(_ joined: MemoryRecord, from base: MemoryRecord) -> Bool {
        guard MemoryJoinKind(visitID: base.snapshot.visitID) == .call else { return follow(joined) }
        let typed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let wroteNote = typed != (base.snapshot.ownNote?.visibleBody ?? "")
        rebaseUntouchedFields(from: base, to: joined)
        if wroteNote {
            note = VisitMemoryJoin.note(
                kind: .call, title: nil, body: typed, joined: joined.snapshot.ownNote?.visibleBody, joinedTitle: nil
            ) ?? ""
        }
        return false
    }

    /// Moves the form onto the partner's memory of the visit this one joined. When the form's title
    /// differs from the joined memory's, it goes on the first line of the note. Returns whether it did.
    private mutating func follow(_ joined: MemoryRecord) -> Bool {
        let movesTitle = VisitMemoryJoin.note(title: title, body: nil, joinedTitle: joined.snapshot.title) != nil
        note = VisitMemoryJoin.note(title: title, body: note, joinedTitle: joined.snapshot.title) ?? ""
        title = joined.snapshot.title ?? ""
        date = MemoryTimeline.pickerDate(forLocalDate: joined.snapshot.memoryDate) ?? date
        place = joined.snapshot.place
        return movesTitle
    }

    /// The durable part of an edit. New photo and video picks remain unsaved until attached.
    func savedBaseline(from record: MemoryRecord) -> MemoryDraft {
        var baseline = MemoryDraft(
            title: record.snapshot.title ?? "",
            date: MemoryTimeline.pickerDate(forLocalDate: record.snapshot.memoryDate) ?? record.snapshot.createdAt,
            note: record.snapshot.ownNote?.visibleBody ?? "",
            media: [],
            place: record.snapshot.place
        )
        baseline.existingDescriptions = existingDescriptions.reduce(into: [:]) { result, entry in
            result[entry.key] = record.snapshot.media.first { $0.mediaAssetID == entry.key }?.accessibilityText
        }
        return baseline
    }
}
