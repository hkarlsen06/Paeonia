import Foundation

nonisolated protocol PrivacySafetyGateway: Actor {
    func loadPrivacyRequests() async throws -> [PrivacyRequestRemoteRow]

    func createPrivacyRequest(
        id: UUID,
        kind: PrivacyRequestKind,
        requesterNote: String?
    ) async throws -> PrivacyRequestRemoteRow

    /// What this phone can open from the target, for the reporter to choose from.
    func loadReportEvidence(target: PrivacyReportTarget) async throws -> ReportEvidence

    /// Only the selected evidence leaves this phone.
    func submitReportAndLeave(_ submission: PrivacyReportSubmission) async throws -> UUID
}

actor LivePrivacySafetyGateway: PrivacySafetyGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck
    private var isSubmittingReport = false
    /// Keep openings only for the current attempt. A lost reply retries the same storage ids.
    private var pendingOperation: UUID?
    private var uploadedEvidence: [UUID: (ReportAttachment.Binding, DisclosedReportEvidence.Upload)] = [:]

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func loadPrivacyRequests() async throws -> [PrivacyRequestRemoteRow] {
        let list: PrivacyRequestRemoteRows = try await client.query("identity:get_privacy_requests")
        return list.rows
    }

    func createPrivacyRequest(
        id: UUID,
        kind: PrivacyRequestKind,
        requesterNote: String?
    ) async throws -> PrivacyRequestRemoteRow {
        try await client.mutation(
            "identity:create_privacy_request",
            args: CreatePrivacyRequestArguments(
                id: id,
                kind: kind,
                requesterNote: requesterNote
            )
        )
    }

    func loadReportEvidence(target: PrivacyReportTarget) async throws -> ReportEvidence {
        if case .conduct = target { return .none }
        try await PaeoniaSignedIn.require(isSignedIn)
        let row: ReportEvidenceSourceRow? = try await client.query(
            "reports:get_report_evidence_source", args: ReportTargetArguments(target: target)
        )
        guard let row else { return .none }
        let encryption = client.encryption
        let user = try encryption.requireOnlineIdentity().userID
        var (items, unavailable) = try ReportEvidenceReader.texts(row, target: target, encryption: encryption)
        var remaining = ReportEvidence.maximumBytes
        for file in row.files {
            do {
                try Task.checkCancellation()
                guard items.count < ReportEvidence.maximumItems, remaining > 0,
                      let (use, kind) = ReportEvidenceReader.download(
                          for: file, target: target, author: row.reportedUserID
                      ),
                      let media = try await client.authorizedMedia(for: file.mediaAssetID, use: use),
                      media.reference.item.ownerUserID == row.reportedUserID,
                      media.reference.byteSize <= (try EncryptedMediaStream.ciphertextLength(for: remaining)) else {
                    unavailable += 1
                    continue
                }
                let data = try await media.download()
                guard data.count <= remaining else { throw ContentProtectionError.malformed }
                remaining -= data.count
                let metadata = try EncryptedMedia.metadata(reference: media.reference, encryption: encryption)
                items.append(ReportEvidenceItem(content: .file(try ReportEvidenceItem.File(
                    sourceAssetID: file.mediaAssetID, kind: kind, mimeType: metadata.mimeType, data: data
                ))))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unavailable += 1
            }
        }
        guard try encryption.requireOnlineIdentity().userID == user else { throw ContentProtectionError.revoked }
        let source = ReportEvidence.Source(userID: user, target: target)
        return ReportEvidence(revision: row.revision, items: items, unavailableCount: unavailable, source: source)
    }

    func submitReportAndLeave(_ submission: PrivacyReportSubmission) async throws -> UUID {
        guard !isSubmittingReport else { throw PrivacySafetyServiceError.requestSubmissionInProgress }
        isSubmittingReport = true
        defer { isSubmittingReport = false }
        return try await submit(submission)
    }

    private func submit(_ submission: PrivacyReportSubmission) async throws -> UUID {
        // The backend derives the reporter and active relationship from the
        // signed-in user. Requiring the session locally prevents an anonymous
        // safety request that cannot end access from looking like it was submitted.
        try await PaeoniaSignedIn.require(isSignedIn)
        let operation = submission.operation
        let draft = submission.draft
        if pendingOperation != operation.id {
            uploadedEvidence.removeAll()
            pendingOperation = operation.id
        }
        try requireSource(draft)
        var disclosed: [DisclosedReportEvidence] = []
        for item in draft.evidence.items {
            switch item.content {
            case let .text(field, text):
                disclosed.append(.text(field: field, text: text, revision: draft.evidence.revision))
            case let .file(file):
                disclosed.append(.file(try await upload(file, evidence: draft.evidence, operation: operation.id)))
            }
        }

        try Task.checkCancellation()
        guard pendingOperation == operation.id else { throw CancellationError() }
        try requireSource(draft)
        let request = SubmitReportAndLeaveRequest(
            target: draft.target, reason: draft.reason, note: draft.note, blockPartner: draft.blockPartner,
            evidence: disclosed, operation: operation
        )
        do {
            let id: UUID = try await client.mutation("reports:submit_leave_and_report", args: request)
            if pendingOperation == operation.id { uploadedEvidence.removeAll() }
            return id
        } catch let error as PaeoniaConvexError {
            // A definitive refusal (e.g. an orphan already swept) needs a fresh upload. Keep
            // the same openings across a lost reply, when the report may already exist.
            if case let .server(code, _) = error, ["22023", "23514", "40001", "42501"].contains(code ?? ""),
               pendingOperation == operation.id {
                uploadedEvidence.removeAll()
            }
            throw error
        }
    }

    private func requireSource(_ draft: PrivacyReportSubmission.Draft) throws {
        guard !draft.evidence.items.isEmpty else { return }
        let user = try client.encryption.requireOnlineIdentity().userID
        guard draft.evidence.source == .init(userID: user, target: draft.target) else {
            throw ContentProtectionError.wrongContext
        }
    }

    private func upload(
        _ file: ReportEvidenceItem.File, evidence: ReportEvidence, operation: UUID
    ) async throws -> DisclosedReportEvidence.Upload {
        try Task.checkCancellation()
        guard let source = evidence.source, try client.encryption.requireOnlineIdentity().userID == source.userID else {
            throw ContentProtectionError.revoked
        }
        let binding = ReportAttachment.Binding(
            reporter: source.userID, target: source.target, operation: operation,
            revision: evidence.revision, file: file
        )
        if let (previous, upload) = uploadedEvidence[file.sourceAssetID] {
            guard binding == previous else { throw ContentProtectionError.conflictingRevision }
            return upload
        }
        let response: ReportEvidenceUploadResponse = try await client.mutation(
            "reports:create_report_evidence_upload",
            args: ReportEvidenceUploadArguments(target: source.target, sourceAssetID: file.sourceAssetID)
        )
        try Task.checkCancellation()
        let attachment = try ReportAttachment(file, binding: binding)
        let storageID = try await client.upload(
            attachment.ciphertext, contentType: attachment.contentType, to: response.uploadURL
        )
        guard pendingOperation == operation else { throw CancellationError() }
        let upload = attachment.disclosed(storageID: storageID)
        uploadedEvidence[file.sourceAssetID] = (binding, upload)
        return upload
    }
}

nonisolated private struct ReportTargetArguments: Encodable {
    let target: PrivacyReportTarget

    enum CodingKeys: String, CodingKey {
        case kind = "p_target_kind"
        case id = "p_target_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(target.kind, forKey: .kind)
        try container.encode(target.id, forKey: .id)
    }
}

nonisolated private struct ReportEvidenceUploadArguments: Encodable {
    let target: PrivacyReportTarget
    let sourceAssetID: UUID

    enum CodingKeys: String, CodingKey {
        case kind = "p_target_kind"
        case id = "p_target_id"
        case sourceAssetID = "p_source_media_asset_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(target.kind, forKey: .kind)
        try container.encode(target.id, forKey: .id)
        try container.encode(sourceAssetID, forKey: .sourceAssetID)
    }
}

nonisolated private struct ReportEvidenceUploadResponse: Decodable {
    let uploadURL: URL

    enum CodingKeys: String, CodingKey {
        case uploadURL = "upload_url"
    }
}

/// One part of the evidence as `reports:submit_leave_and_report` takes it (`p_evidence`).
nonisolated enum DisclosedReportEvidence: Encodable, Equatable, Sendable {
    /// The consent text the report screen shows. Change it with the copy.
    static let disclosureVersion = 1

    struct Upload: Equatable, Sendable {
        let sourceAssetID: UUID
        let storageID: String
        let mimeType: String
        let byteSize: Int
        let sha256: String
        let ciphertextSHA256: String
        let opening: Data
        let revision: UUID?
    }

    case text(field: String, text: String, revision: UUID?)
    case file(Upload)

    enum CodingKeys: String, CodingKey {
        case kind, field, text, revision
        case sourceAssetID = "source_media_asset_id"
        case storageID = "storage_id"
        case mimeType = "mime_type"
        case byteSize = "byte_size"
        case sha256
        case ciphertextSHA256 = "ciphertext_sha256"
        case opening
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .text(field, text, revision):
            try container.encode("text", forKey: .kind)
            try container.encode(field, forKey: .field)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(revision, forKey: .revision)
        case let .file(upload):
            try container.encode("file", forKey: .kind)
            try container.encode(upload.sourceAssetID, forKey: .sourceAssetID)
            try container.encode(upload.storageID, forKey: .storageID)
            try container.encode(upload.mimeType, forKey: .mimeType)
            try container.encode(upload.byteSize, forKey: .byteSize)
            try container.encode(upload.sha256, forKey: .sha256)
            try container.encode(upload.ciphertextSHA256, forKey: .ciphertextSHA256)
            try container.encode(upload.opening, forKey: .opening)
            try container.encodeIfPresent(upload.revision, forKey: .revision)
        }
    }
}

nonisolated private struct CreatePrivacyRequestArguments: Encodable {
    let id: UUID
    let kind: PrivacyRequestKind
    let requesterNote: String?

    enum CodingKeys: String, CodingKey {
        case id = "p_id"
        case kind = "p_kind"
        case requesterNote = "p_requester_note"
    }
}

nonisolated struct SubmitReportAndLeaveRequest: Encodable {
    let reason: PrivacyReportReason
    let note: String?
    let targetKind: String
    let targetID: UUID
    let targetAuxID: UUID? = nil
    let blockReportedUser: Bool
    let evidence: [DisclosedReportEvidence]
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(
        target: PrivacyReportTarget,
        reason: PrivacyReportReason,
        note: String?,
        blockPartner: Bool,
        evidence: [DisclosedReportEvidence] = [],
        operation: SyncClientOperation
    ) {
        self.evidence = evidence
        self.reason = reason
        self.note = note
        self.targetKind = target.kind
        self.targetID = target.id
        self.blockReportedUser = blockPartner
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case reason = "p_reason"
        case note = "p_note"
        case targetKind = "p_target_kind"
        case targetID = "p_target_id"
        case targetAuxID = "p_target_aux_id"
        case blockReportedUser = "p_block_reported_user"
        case evidence = "p_evidence"
        case disclosureVersion = "p_disclosure_version"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reason, forKey: .reason)
        if let note {
            try container.encode(note, forKey: .note)
        } else {
            try container.encodeNil(forKey: .note)
        }
        try container.encode(targetKind, forKey: .targetKind)
        try container.encode(targetID, forKey: .targetID)
        try container.encodeNil(forKey: .targetAuxID)
        try container.encode(blockReportedUser, forKey: .blockReportedUser)
        // A report without evidence sends what older apps send.
        if !evidence.isEmpty {
            try container.encode(evidence, forKey: .evidence)
            try container.encode(DisclosedReportEvidence.disclosureVersion, forKey: .disclosureVersion)
        }
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}
