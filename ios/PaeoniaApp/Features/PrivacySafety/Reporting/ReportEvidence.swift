import CryptoKit
import Foundation

/// Freeze the draft with its operation. A lost reply can only retry this exact selection.
nonisolated struct PrivacyReportSubmission: Equatable, Sendable {
    struct Draft: Equatable, Sendable {
        let target: PrivacyReportTarget
        let reason: PrivacyReportReason
        let note: String?
        let blockPartner: Bool
        let evidence: ReportEvidence

        init(
            target: PrivacyReportTarget, reason: PrivacyReportReason, note: String?,
            blockPartner: Bool, evidence: ReportEvidence
        ) {
            let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.target = target
            self.reason = reason
            self.note = trimmed?.isEmpty == false ? trimmed : nil
            self.blockPartner = blockPartner
            self.evidence = evidence
        }
    }

    let draft: Draft
    let operation: SyncClientOperation
}

/// One part of the reported content the reporter can choose to show Paeonia's safety team. This
/// phone decrypted it. Only parts the reporter turns on become readable when the report is sent.
nonisolated struct ReportEvidenceItem: Identifiable, Hashable, Sendable {
    enum FileKind: String, Hashable, Sendable {
        case photo
        case video
        case voice
    }

    struct File: Hashable, Sendable {
        let sourceAssetID: UUID
        let kind: FileKind
        let mimeType: String
        let byteCount: Int
        let sha256: String
        let data: Data?
        let preview: ReportMediaPreview?
        var movie: ReportMediaPreview? { kind == .video ? preview : nil }

        init(sourceAssetID: UUID, kind: FileKind, mimeType: String, data: Data) throws {
            self.sourceAssetID = sourceAssetID
            self.kind = kind
            self.mimeType = mimeType
            byteCount = data.count
            sha256 = SHA256.hash(data: data).paeoniaHexString
            // Small items fit within 16 MiB across the entire selection. Leave larger buffers
            // file-backed when safe to do so, including the bytes used by the preview controls.
            if kind == .video || data.count > 1_048_576 {
                let preview = try ReportMediaPreview(data, kind: kind)
                self.preview = preview
                self.data = kind == .video ? nil : try Data(contentsOf: preview.url, options: .mappedIfSafe)
            } else {
                preview = nil
                self.data = data
            }
        }

        func contents() throws -> Data {
            guard let preview else {
                guard let data else { throw ContentProtectionError.missingKey }
                return data
            }
            // The preview can outlive a sign-out purge. Re-read the source only when chosen.
            try Task.checkCancellation()
            let file = try Data(contentsOf: preview.url, options: .mappedIfSafe)
            guard file.count == byteCount, SHA256.hash(data: file).paeoniaHexString == sha256 else {
                throw ContentProtectionError.wrongContext
            }
            return file
        }
    }

    enum Content: Hashable, Sendable {
        case text(field: String, text: String)
        case file(File)
    }

    let content: Content

    var id: String {
        switch content {
        case let .text(field, _): "text:\(field)"
        case let .file(file): "file:\(file.sourceAssetID.encryptionID)"
        }
    }
}

/// Larger previews are file-backed so the system can reclaim their pages during selection.
/// The owner of the preview unlinks the file. App startup purges it after a crash.
nonisolated final class ReportMediaPreview: Hashable, Sendable {
    let url: URL

    init(
        _ bytes: Data, kind: ReportEvidenceItem.FileKind,
        in root: URL = FileManager.default.temporaryDirectory
    ) throws {
        let suffix = kind == .video ? "mp4" : "bin"
        url = try PrivateMediaWorkspace.directory(in: root).appending(path: "report-\(UUID().uuidString).\(suffix)")
        do {
            try bytes.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
            try PrivateMediaWorkspace.protect(url)
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func == (lhs: ReportMediaPreview, rhs: ReportMediaPreview) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// What the reporter can share from one target. `revision` is the version of the sealed text the
/// server holds, which the report names so an edit since the preview is refused.
nonisolated struct ReportEvidence: Equatable, Sendable {
    struct Source: Equatable, Sendable {
        let userID: UUID
        let target: PrivacyReportTarget
    }

    static let maximumItems = 16
    static let maximumBytes = 256 * 1_024 * 1_024
    let revision: UUID?
    let items: [ReportEvidenceItem]
    /// Parts this phone could not open, so it can neither show nor send them.
    let unavailableCount: Int
    var source: Source?

    static let none = ReportEvidence(revision: nil, items: [], unavailableCount: 0)

    func selecting(_ ids: Set<String>) -> ReportEvidence {
        ReportEvidence(
            revision: revision, items: items.filter { ids.contains($0.id) }, unavailableCount: 0, source: source
        )
    }
}

/// What `reports:get_report_evidence_source` returns: the target's sealed values, and its files.
nonisolated struct ReportEvidenceSourceRow: Decodable, Sendable {
    struct Text: Decodable, Sendable {
        let field: String
        let value: String
        let object: String
    }

    struct File: Decodable, Sendable {
        let mediaAssetID: UUID
        let mediaType: String
        let uploadPurpose: String

        enum CodingKeys: String, CodingKey {
            case mediaAssetID = "media_asset_id"
            case mediaType = "media_type"
            case uploadPurpose = "upload_purpose"
        }
    }

    let targetKind: String
    let reportedUserID: UUID
    let revision: UUID?
    let texts: [Text]
    let files: [File]

    enum CodingKeys: String, CodingKey {
        case targetKind = "target_kind"
        case reportedUserID = "reported_user_id"
        case revision
        case texts
        case files
    }
}

/// Opens the evidence with bindings built from the target the reporter chose, never from the row,
/// and accepts only the reported partner as author. A value that does not open is left out and
/// counted, never shown raw.
nonisolated enum ReportEvidenceReader {
    static func texts(
        _ row: ReportEvidenceSourceRow, target: PrivacyReportTarget, encryption: PaeoniaEncryption
    ) throws -> (items: [ReportEvidenceItem], unavailable: Int) {
        try requireMatch(row, target: target, encryption: encryption)
        var items: [ReportEvidenceItem] = []
        var unavailable = 0
        for text in row.texts {
            guard let revision = row.revision,
                  let binding = binding(field: text.field, object: text.object, target: target, revision: revision),
                  let value = try? encryption.openText(text.value, for: binding, author: row.reportedUserID),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                unavailable += 1
                continue
            }
            items.append(ReportEvidenceItem(content: .text(field: text.field, text: value)))
        }
        return (items, unavailable)
    }

    /// The row must be about this target and name someone other than the reporter, who is their
    /// partner while the relationship lasts.
    static func requireMatch(
        _ row: ReportEvidenceSourceRow, target: PrivacyReportTarget, encryption: PaeoniaEncryption
    ) throws {
        let identity = try encryption.requireIdentity()
        guard row.targetKind == target.kind, row.reportedUserID != identity.userID,
              identity.partnerID == nil || identity.partnerID == row.reportedUserID else {
            throw ContentProtectionError.wrongContext
        }
    }

    static func binding(
        field: String, object: String, target: PrivacyReportTarget, revision: UUID
    ) -> ContentBinding? {
        let item = target.id.encryptionID
        let revision = revision.encryptionID
        switch (target, field) {
        case (.threadMessage, "body"):
            guard object == item else { return nil }
            return ContentBinding("thread_body", object: item, revision: revision)
        case (.letter, "body"):
            guard object == item else { return nil }
            return ContentBinding("letter_body", object: item, revision: revision, audience: .gated)
        case (.dailyAnswer, "text"), (.dailyAnswer, "option"):
            // The answer id and its question, `answer:instance` or `answer:topic`.
            let parts = object.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == item, let subject = UUID(uuidString: String(parts[1])) else {
                return nil
            }
            let kind = field == "text" ? "daily_text" : "daily_option"
            return ContentBinding(kind, object: "\(item):\(subject.encryptionID)", revision: revision, audience: .gated)
        default:
            return nil
        }
    }

    /// Constrain the signed media description with the parent the reporter selected. For a direct
    /// asset report the selected identifier names the asset itself.
    static func download(
        for file: ReportEvidenceSourceRow.File, target: PrivacyReportTarget, author: UUID
    ) -> (use: MediaDownloadUse, kind: ReportEvidenceItem.FileKind)? {
        guard let purpose = MediaReadContext.Purpose(rawValue: file.uploadPurpose),
              let context = context(for: target, purpose: purpose, asset: file.mediaAssetID, author: author)
        else { return nil }
        switch (purpose, file.mediaType) {
        case (.chat, "image"), (.daily, "image"), (.widgetPhoto, "image"),
             (.memory, "image"), (.story, "image"), (.letter, "image"):
            return (.attachment(context), .photo)
        case (.voice, "voice"):
            return (.attachment(context), .voice)
        case (.chat, "video"), (.memory, "video"), (.story, "video"):
            return (.attachment(context.video), .video)
        default:
            return nil
        }
    }

    private static func context(
        for target: PrivacyReportTarget, purpose: MediaReadContext.Purpose, asset: UUID, author: UUID
    ) -> MediaReadContext? {
        switch (target, purpose) {
        case (.threadMessage, .chat), (.threadMessage, .voice),
             (.dailyAnswer, .daily), (.dailyAnswer, .voice), (.letter, .letter):
            MediaReadContext(purpose, parentID: target.id, authorID: author)
        case (.mediaAsset, _) where target.id == asset:
            MediaReadContext(purpose, authorID: author)
        default:
            nil
        }
    }
}
