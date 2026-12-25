import Foundation

nonisolated enum MemoryModerationStatus: Codable, Equatable, Sendable {
    case pendingReview
    case visible
    case hidden
    case removed
    case rejected
    case unknown(String)

    init(rawValue: String) {
        switch rawValue {
        case "pending_review":
            self = .pendingReview
        case "visible":
            self = .visible
        case "hidden":
            self = .hidden
        case "removed":
            self = .removed
        case "rejected":
            self = .rejected
        default:
            self = .unknown(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .pendingReview:
            "pending_review"
        case .visible:
            "visible"
        case .hidden:
            "hidden"
        case .removed:
            "removed"
        case .rejected:
            "rejected"
        case let .unknown(rawValue):
            rawValue
        }
    }

    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

nonisolated struct MemoryNoteSnapshot: Codable, Equatable, Sendable {
    let noteID: UUID?
    let userID: UUID?
    let body: String?
    let revision: Int?
    let updatedAt: Date?
    let deletedAt: Date?
    let moderationStatus: MemoryModerationStatus?

    init(
        noteID: UUID?,
        userID: UUID?,
        body: String?,
        revision: Int?,
        updatedAt: Date?,
        deletedAt: Date?,
        moderationStatus: MemoryModerationStatus?
    ) {
        self.noteID = noteID
        self.userID = userID
        self.body = body
        self.revision = revision
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.moderationStatus = moderationStatus
    }

    var isVisible: Bool {
        deletedAt == nil && moderationStatus == .visible
    }

    /// The text to show, or nil when the note is gone, hidden or empty.
    var visibleBody: String? {
        guard isVisible, let body, !body.isEmpty else { return nil }
        return body
    }
}

/// What a memory's media file is. The server's `media_type`.
nonisolated enum MemoryMediaKind: String, Codable, Sendable {
    case image
    case video
    case voice
}

nonisolated struct MemoryMediaSnapshot: Codable, Equatable, Sendable {
    let memoryMediaID: UUID
    let mediaAssetID: UUID
    let ownerUserID: UUID
    let kind: MemoryMediaKind
    /// A video's length. Nil for a photo.
    let durationMs: Int?
    /// The clip of a Live Photo, which plays over the photo. Nil for a still photo or a video.
    let motionAssetID: UUID?
    let sortOrder: Int
    let deletedAt: Date?
    let moderationStatus: MemoryModerationStatus
    let assetDeletedAt: Date?
    let assetModerationStatus: MemoryModerationStatus
    let assetStorageDeleteStatus: String
    var accessibilityText: String?
    let updatedAt: Date

    init(
        memoryMediaID: UUID,
        mediaAssetID: UUID,
        ownerUserID: UUID,
        kind: MemoryMediaKind = .image,
        durationMs: Int? = nil,
        motionAssetID: UUID? = nil,
        sortOrder: Int,
        deletedAt: Date? = nil,
        moderationStatus: MemoryModerationStatus = .visible,
        assetDeletedAt: Date? = nil,
        assetModerationStatus: MemoryModerationStatus = .visible,
        assetStorageDeleteStatus: String = "none",
        updatedAt: Date,
        accessibilityText: String? = nil
    ) {
        self.memoryMediaID = memoryMediaID
        self.mediaAssetID = mediaAssetID
        self.ownerUserID = ownerUserID
        self.kind = kind
        self.durationMs = durationMs
        self.motionAssetID = motionAssetID
        self.sortOrder = sortOrder
        self.deletedAt = deletedAt
        self.moderationStatus = moderationStatus
        self.assetDeletedAt = assetDeletedAt
        self.assetModerationStatus = assetModerationStatus
        self.assetStorageDeleteStatus = assetStorageDeleteStatus
        self.updatedAt = updatedAt
        self.accessibilityText = accessibilityText
    }

    var isVisible: Bool {
        deletedAt == nil
            && moderationStatus == .visible
            && assetDeletedAt == nil
            && assetModerationStatus == .visible
            && assetStorageDeleteStatus == "none"
    }

    var isVideo: Bool {
        kind == .video
    }

    var media: MediaReference {
        isVideo ? .video(mediaAssetID, durationMs: durationMs) : .photo(mediaAssetID)
    }

    var mediaContext: MediaReadContext {
        .init(.memory, parentID: memoryMediaID, authorID: ownerUserID)
    }
}

/// Where a memory happened. The same JSON shape is stored on this device, queued for the
/// server, and returned by `get_memories`. City and country are saved with the place so
/// the map can count places without looking addresses up again.
nonisolated struct MemoryPlace: Codable, Hashable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double
    let city: String?
    /// ISO 3166 two-letter code, such as "NO".
    let countryCode: String?

    enum CodingKeys: String, CodingKey {
        case name
        case latitude
        case longitude
        case city
        case countryCode = "country_code"
    }
}

/// What the calls behind a call memory left (`get_memories`' `call`): how long they lasted
/// together, the games played and the first daily question answered. Nil on any other memory, and
/// on a call memory until its call ends.
nonisolated struct MemoryCall: Codable, Hashable, Sendable {
    nonisolated struct Question: Codable, Hashable, Sendable {
        let shortPromptEN: String
        let shortPromptNB: String

        enum CodingKeys: String, CodingKey {
            case shortPromptEN = "short_prompt_en"
            case shortPromptNB = "short_prompt_nb"
        }

        func shortPrompt(for locale: Locale) -> String {
            let code = locale.language.languageCode?.identifier
            return code == "nb" || code == "no" ? shortPromptNB : shortPromptEN
        }
    }

    let durationSeconds: Int
    /// In the order they were played.
    let games: [GameKind]
    let question: Question?

    init(durationSeconds: Int, games: [GameKind] = [], question: Question? = nil) {
        self.durationSeconds = durationSeconds
        self.games = games
        self.question = question
    }

    enum CodingKeys: String, CodingKey {
        case durationSeconds = "duration_seconds"
        case games
        case question = "daily_question"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        durationSeconds = try container.decode(Int.self, forKey: .durationSeconds)
        // A game this build doesn't know is left out rather than failing the whole memory.
        games = try container.decode([String].self, forKey: .games).compactMap(GameKind.init(rawValue:))
        question = try container.decodeIfPresent(Question.self, forKey: .question)
    }
}

nonisolated struct MemorySnapshot: Codable, Equatable, Sendable {
    let ownerUserID: UUID
    let memoryID: UUID
    let coupleID: UUID
    let title: String?
    /// ISO `yyyy-MM-dd` couple-local date from the backend `date` column.
    let memoryDate: String
    let place: MemoryPlace?
    let createdByUserID: UUID
    let lastEditedByUserID: UUID
    let revision: Int
    let moderationStatus: MemoryModerationStatus
    let deletedAt: Date?
    let createdAt: Date
    let updatedAt: Date
    let syncUpdatedAt: Date
    let ownNote: MemoryNoteSnapshot?
    let partnerNote: MemoryNoteSnapshot?
    let visibleMemoryMediaIDs: [UUID]
    let visibleMediaAssetIDs: [UUID]
    let media: [MemoryMediaSnapshot]
    let threadID: UUID?
    /// The visit the partners made this memory for, if any.
    let visitID: UUID?
    /// What the memory's call left, on a memory of a call.
    let call: MemoryCall?

    /// Midnight UTC of the memory's day, or when it was saved if the date is malformed.
    var displayDate: Date { MemoryTimeline.parseLocalDate(memoryDate) ?? createdAt }

    init(
        ownerUserID: UUID,
        memoryID: UUID,
        coupleID: UUID,
        title: String?,
        memoryDate: String,
        place: MemoryPlace?,
        createdByUserID: UUID,
        lastEditedByUserID: UUID,
        revision: Int,
        moderationStatus: MemoryModerationStatus,
        deletedAt: Date?,
        createdAt: Date,
        updatedAt: Date,
        syncUpdatedAt: Date,
        ownNote: MemoryNoteSnapshot?,
        partnerNote: MemoryNoteSnapshot?,
        visibleMemoryMediaIDs: [UUID],
        visibleMediaAssetIDs: [UUID],
        media: [MemoryMediaSnapshot],
        threadID: UUID?,
        visitID: UUID?,
        call: MemoryCall? = nil
    ) {
        self.ownerUserID = ownerUserID
        self.memoryID = memoryID
        self.coupleID = coupleID
        self.title = title
        self.memoryDate = memoryDate
        self.place = place
        self.createdByUserID = createdByUserID
        self.lastEditedByUserID = lastEditedByUserID
        self.revision = revision
        self.moderationStatus = moderationStatus
        self.deletedAt = deletedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.syncUpdatedAt = syncUpdatedAt
        self.ownNote = ownNote
        self.partnerNote = partnerNote
        self.visibleMemoryMediaIDs = visibleMemoryMediaIDs
        self.visibleMediaAssetIDs = visibleMediaAssetIDs
        self.media = media
        self.threadID = threadID
        self.visitID = visitID
        self.call = call
    }

    var isVisible: Bool {
        deletedAt == nil && moderationStatus == .visible
    }

    /// Every visible memory has a nonempty title. Only a locally redacted snapshot
    /// is visible without one. SwiftData already stores the nullable title.
    var isUnavailable: Bool { isVisible && title == nil }

    /// The partner added a photo, a video or a note that shows, so deleting the memory takes that too.
    var hasPartnerContent: Bool {
        partnerNote?.visibleBody != nil || media.contains { $0.isVisible && $0.ownerUserID != ownerUserID }
    }

    /// The files this memory shows, a Live Photo's clip with its photo. A deleted or hidden memory
    /// shows none, and the files that stop showing leave this phone's caches.
    var shownMediaAssetIDs: Set<UUID> {
        guard isVisible else { return [] }
        let shown = media.filter(\.isVisible)
        return Set(visibleMediaAssetIDs).union(shown.map(\.mediaAssetID)).union(shown.compactMap(\.motionAssetID))
    }

    /// The photos and videos the server lists as shown, in its order.
    var visibleMedia: [MemoryMediaSnapshot] {
        let byAssetID = Dictionary(media.map { ($0.mediaAssetID, $0) }) { _, latest in latest }
        return visibleMediaAssetIDs.compactMap { byAssetID[$0] }.filter { $0.kind != .voice }
    }

    /// What a card shows for the memory: its first photo, else the first frame of its first video.
    var cover: MemoryMediaSnapshot? {
        let shown = visibleMedia
        return shown.first { $0.kind == .image } ?? shown.first
    }

    /// The first photo, for small tiles that show a heart without one rather than load a video.
    var firstPhotoAssetID: UUID? { firstPhoto?.mediaAssetID }

    var firstPhoto: MemoryMediaSnapshot? { visibleMedia.first { $0.kind == .image } }
}

nonisolated struct MemoryRecord: Codable, Equatable, Sendable {
    var snapshot: MemorySnapshot
    var syncStatus: SyncRecordStatus
    var pendingOperationID: UUID?
    var conflictReason: String?
    var localUpdatedAt: Date

    init(
        snapshot: MemorySnapshot,
        syncStatus: SyncRecordStatus = .clean,
        pendingOperationID: UUID? = nil,
        conflictReason: String? = nil,
        localUpdatedAt: Date = Date()
    ) {
        self.snapshot = snapshot
        self.syncStatus = syncStatus
        self.pendingOperationID = pendingOperationID
        self.conflictReason = conflictReason
        self.localUpdatedAt = localUpdatedAt
    }
}

extension MemoryMediaSnapshot {
    nonisolated func removed(at date: Date) -> Self {
        MemoryMediaSnapshot(
            memoryMediaID: memoryMediaID,
            mediaAssetID: mediaAssetID,
            ownerUserID: ownerUserID,
            kind: kind,
            durationMs: durationMs,
            motionAssetID: motionAssetID,
            sortOrder: sortOrder,
            deletedAt: date,
            moderationStatus: moderationStatus,
            assetDeletedAt: assetDeletedAt,
            assetModerationStatus: assetModerationStatus,
            assetStorageDeleteStatus: assetStorageDeleteStatus,
            updatedAt: date
        )
    }

    nonisolated func applying(_ edits: [MemoryPhotoDescription], author: UUID) -> Self {
        var result = self
        if ownerUserID == author, let edit = edits.first(where: { $0.mediaAssetID == mediaAssetID }) {
            result.accessibilityText = edit.text
        }
        return result
    }
}
