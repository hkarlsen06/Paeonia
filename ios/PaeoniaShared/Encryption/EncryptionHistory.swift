import CryptoKit
import Foundation

package nonisolated struct ReleasedPage: Decodable, Sendable {
    let envelopes: [String]
    package let cursor: String?

    package init(envelopes: [String], cursor: String?) {
        self.envelopes = envelopes
        self.cursor = cursor
    }
}

package nonisolated struct HistoryUpload: Encodable, Sendable {
    @EncryptionID package var id: UUID
    @EncryptionID package var deviceID: UUID
    @EncryptionID package var grantID: UUID
    package let page: Int
    package let packet: Data
    package let signature: Data

    enum CodingKeys: String, CodingKey {
        case id, page, packet, signature
        case grantID = "grant_id"
        case deviceID = "device_id"
    }
}

/// Only the approved endpoint learns the random key, authenticated count and
/// request context. An unclaimed transfer never unlocks from a login alone.
package nonisolated struct HistoryGrant: Codable, Sendable {
    private static let kinds: Set<String> = [
        "daily_text", "daily_option", "daily_partner", "letter_body", "letter_template", "media_description",
        "media_daily_answer_media", "media_voice_note", "media_thread_media", "media_letter_image",
        "media_guess_my_spot_photo", "media_exquisite_corpse_drawing", "media_exquisite_corpse_strip",
        "mind_meld_word", "consensio_spot", "guess_spot", "creature_idea", "creature_idea_id",
        "piccante_chili", "piccante_note"
    ]

    package let id: UUID
    package let requestHash: String
    private let key: Data
    private(set) var pageCount: Int

    private static let entriesPerPage = 192
    private static let maximumPages = 2_048

    package init(request: EncryptionRequest) throws {
        id = UUID()
        requestHash = try request.transcript.transcriptHash
        key = SymmetricKey(size: .bits256).encryptionBytes
        pageCount = 0
    }

    private func context(_ page: Int) -> Data {
        Data("no.paeonia.history1.\(requestHash).\(id.encryptionID).\(page)".utf8)
    }

    /// An approver must hold the exact key, know the signer and be able to
    /// open the item. A missing older grant cannot be amplified into a new one.
    package static func entry(_ value: String, session: EncryptionSession) throws -> (String, Data) {
        let cipher = try ContentCipher(value)
        let header = cipher.header
        guard header.binding.audience == .gated, kinds.contains(header.binding.kind),
              header.couple == session.identity.coupleID, header.epoch != nil,
              header.author == session.identity.userID || header.author == session.identity.partnerID else {
            throw ContentProtectionError.wrongContext
        }
        _ = try cipher.open(using: session)
        return try (header.encoded.transcriptHash, session.wrappingKey(for: header).encryptionBytes)
    }

    package static func prepare(
        request: EncryptionRequest, session: EncryptionSession,
        keys: InstallationKeys, remote: any EncryptionRemote
    ) async throws -> HistoryGrant? {
        guard request.scope != .personal, request.coupleID == session.identity.coupleID,
              request.userID == session.identity.partnerID, request.approverID == session.identity.userID,
              request.epochID == session.identity.epochID, keys.id == session.identity.deviceID else {
            throw ContentProtectionError.unverified
        }
        var grant = try Self(request: request)
        var items: [String: Data] = [:]
        var visited = Set<String>()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            try request.check()
            let response = try await remote.releasedPage(request.id, cursor: cursor)
            for value in response.envelopes {
                // Both current installations already have the active period's key.
                if request.scope == .history, try ContentCipher.inspect(value).epoch == request.epochID { continue }
                do {
                    let (digest, key) = try entry(value, session: session)
                    items[digest] = key
                } catch ContentProtectionError.missingKey {
                    continue
                }
                if items.count == entriesPerPage {
                    try await grant.upload(items, request: request, keys: keys, remote: remote)
                    items.removeAll(keepingCapacity: true)
                }
            }
            cursor = response.cursor
            if let cursor, !visited.insert(cursor).inserted { throw ContentProtectionError.malformed }
        } while cursor != nil
        if !items.isEmpty {
            try await grant.upload(items, request: request, keys: keys, remote: remote)
        }
        return grant.pageCount == 0 ? nil : grant
    }

    private mutating func upload(
        _ items: [String: Data], request: EncryptionRequest, keys: InstallationKeys, remote: any EncryptionRemote
    ) async throws {
        guard pageCount < Self.maximumPages else { throw ContentProtectionError.malformed }
        try Task.checkCancellation()
        let sealed = try AES.GCM.seal(
            JSONEncoder().encode(items), using: SymmetricKey(data: key), authenticating: context(pageCount)
        )
        guard let packet = sealed.combined, packet.count <= 32_768 else { throw ContentProtectionError.malformed }
        let message = try [
            "history1", request.transcript, keys.id.encryptionID, id.encryptionID,
            String(pageCount), packet.base64EncodedString().transcriptHash
        ].joined(separator: ".")
        let upload = try HistoryUpload(
            id: request.id, deviceID: keys.id, grantID: id, page: pageCount,
            packet: packet, signature: message.signed(by: keys.signing)
        )
        try await remote.storePage(upload)
        pageCount += 1
    }

    package func recover(from remote: any EncryptionRemote) async throws -> [String: SymmetricKey] {
        guard key.count == 32, (1...Self.maximumPages).contains(pageCount) else {
            throw ContentProtectionError.malformed
        }
        var result: [String: SymmetricKey] = [:]
        for index in 0..<pageCount {
            try Task.checkCancellation()
            let packet = try await remote.historyPage(id, page: index)
            guard packet.count <= 32_768 else { throw ContentProtectionError.malformed }
            let data = try AES.GCM.open(
                AES.GCM.SealedBox(combined: packet), using: SymmetricKey(data: key), authenticating: context(index)
            )
            let keys = try JSONDecoder().decode([String: Data].self, from: data)
            guard (1...Self.entriesPerPage).contains(keys.count) else { throw ContentProtectionError.malformed }
            for (digest, value) in keys {
                guard digest.utf8.count == 64, value.count == 32 else { throw ContentProtectionError.malformed }
                let recovered = SymmetricKey(data: value)
                if let previous = result[digest], previous != recovered {
                throw ContentProtectionError.conflictingRevision
            }
                result[digest] = recovered
            }
        }
        return result
    }
}
