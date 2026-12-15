import Foundation

nonisolated extension PaeoniaConvexClient {
    /// Called only by the approved device after consent. A transport or verification
    /// failure stops the pass. An unsupported source remains untouched and is counted.
    func importLegacyMedia() async throws -> Int {
        try await LegacyMediaImporter(client: self).run()
    }
}

nonisolated struct LegacyMediaImporter: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (URL, URLResponse)
    private let client: PaeoniaConvexClient
    private let staging: LegacyMediaStaging
    private let fetch: Fetch
    private let owner: EncryptionIdentity

    init(
        client: PaeoniaConvexClient, staging: LegacyMediaStaging = .shared,
        fetch: @escaping Fetch = LegacyMediaSession.fetch
    ) throws {
        self.client = client
        self.staging = staging
        self.fetch = fetch
        owner = try client.encryption.requireIdentity()
    }

    func run() async throws -> Int {
        var unsupported = 0
        var visited = Set<String>()
        var cursor: String?
        await staging.sweep()
        repeat {
            let page = try await discover(cursor)
            guard page.items.count <= 12, (0...12).contains(page.unsupported),
                  page.items.count + page.unsupported <= 12 else { throw ContentProtectionError.malformed }
            unsupported += page.unsupported
            for item in page.items {
                do {
                    try await migrate(item)
                } catch LegacyMediaError.unsupported {
                    unsupported += 1
                }
            }
            cursor = page.cursor
            if let cursor, cursor.isEmpty || cursor.utf8.count > 8_192 || !visited.insert(cursor).inserted {
                throw ContentProtectionError.malformed
            }
        } while cursor != nil
        try checkOwner()
        return unsupported
    }

    private func checkOwner() throws {
        try Task.checkCancellation()
        guard try client.encryption.requireIdentity() == owner else { throw ContentProtectionError.revoked }
    }

    private func proof(_ action: String) throws -> String {
        try checkOwner()
        return try LegacyAuthorization.proof(action, encryption: client.encryption)
    }

    private func discover(_ cursor: String?) async throws -> LegacyMediaPage {
        var args = ["proof": try proof("media-list:\(LegacyMediaDigest.text(cursor ?? ""))")]
        args["cursor"] = cursor
        return try await client.query("legacyMedia:discover", args: args)
    }

    private func migrate(_ item: LegacyMediaPage.Item) async throws {
        let id = item.assetID.encryptionID
        guard item.version.utf8.count == 64 else { throw ContentProtectionError.malformed }
        let ticket: LegacyMediaTicket = try await client.mutation("legacyMedia:reserve", args: [
            "asset_id": id, "version": item.version, "proof": try proof("media-reserve:\(id):\(item.version)")
        ])
        try checkOwner()
        guard ticket.source.item.id == item.assetID, ticket.version == item.version,
              (ticket.staged != nil) != (ticket.uploadURL != nil) else { throw ContentProtectionError.wrongContext }
        try ticket.source.validate(owner: owner)
        let original = try await download(ticket, checking: nil)
        defer { try? FileManager.default.removeItem(at: original.url) }
        try await ticket.checkOriginal(original.url)
        try checkOwner()
        let replacement: LegacyMediaReplacement
        if let staged = ticket.staged {
            try ticket.verify(staged, encryption: client.encryption)
            replacement = staged
        } else {
            replacement = try await stage(ticket, original: original)
        }
        let check = try await download(ticket, checking: replacement)
        defer { try? FileManager.default.removeItem(at: check.url) }
        try await ticket.checkDownload(
            check.url, against: original.url, value: replacement, encryption: client.encryption
        )
        let fields = [id, check.challenge.encryptionID, replacement.sha256]
        let receipt = LegacyMediaDigest.text(fields.joined(separator: "\n"))
        try await client.mutation("legacyMedia:commit", args: [
            "asset_id": id, "ticket": ticket.ticket.encryptionID, "sha256": replacement.sha256,
            "challenge": check.challenge.encryptionID,
            "proof": try proof("media-commit:\(ticket.ticket.encryptionID):\(receipt)")
        ])
        await staging.remove(ticket.ticket)
    }

    private func stage(_ ticket: LegacyMediaTicket, original: Download) async throws -> LegacyMediaReplacement {
        let pending = try await staging.prepare(ticket, original: original.url, encryption: client.encryption)
        try checkOwner()
        let storageID: String
        if let uploaded = pending.storageID {
            storageID = uploaded
        } else {
            guard let url = ticket.uploadURL, url.user == nil, url.password == nil, url.host != nil,
                  Self.validUpload(url) else { throw ContentProtectionError.wrongContext }
            storageID = try await client.upload(fromFile: pending.file, contentType: EncryptedMedia.mimeType, to: url)
            try checkOwner()
            try await staging.remember(storageID, for: ticket.ticket)
        }
        let action = LegacyMediaStageRequest.action(
            ticket: ticket.ticket, challenge: original.challenge, storageID: storageID, replacement: pending.replacement
        )
        let request = try LegacyMediaStageRequest(
            ticket: ticket.ticket, storageID: storageID, replacement: pending.replacement, proof: proof(action)
        )
        try await client.mutation("legacyMedia:stage", args: request)
        return pending.replacement
    }

    private static func validUpload(_ url: URL) -> Bool {
        #if DEBUG
        if url.scheme == "http", ["127.0.0.1", "localhost", "[::1]"].contains(url.host) { return true }
        #endif
        return url.scheme == "https"
    }

    private struct Download {
        let url: URL
        let challenge: UUID
    }

    private func download(
        _ ticket: LegacyMediaTicket, checking replacement: LegacyMediaReplacement?
    ) async throws -> Download {
        let phase = replacement == nil ? "source" : "check"
        let identifier = ticket.ticket.encryptionID
        let digest = replacement?.sha256 ?? ticket.version
        let authorization = try proof("media-\(phase):\(identifier):\(digest)")
        var request = try await client.legacyMediaDownloadRequest()
        try checkOwner()
        request.setValue(authorization, forHTTPHeaderField: "X-Paeonia-Proof")
        request.setValue(identifier, forHTTPHeaderField: "X-Paeonia-Ticket")
        request.setValue(phase, forHTTPHeaderField: "X-Paeonia-Phase")
        let (temporary, response) = try await fetch(request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try checkOwner()
        let size = replacement?.byteSize ?? ticket.source.byteSize
        guard let http = response as? HTTPURLResponse, http.url == request.url, http.statusCode == 200,
              let challenge = http.value(forHTTPHeaderField: "X-Paeonia-Challenge").flatMap(UUID.init(uuidString:)),
              try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
            throw LegacyMediaError.verificationFailed
        }
        #if os(macOS)
        // The isolated host proof has no iOS data protection container.
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #else
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: temporary.path)
        let suffix = replacement == nil ? ticket.source.metadata.fileExtension : EncryptedMedia.fileExtension
        let protected = try LegacyMediaScratch.path(for: suffix)
        try FileManager.default.moveItem(at: temporary, to: protected)
        return Download(url: protected, challenge: challenge)
    }
}

/// A bearer, an import proof and a legacy response are never forwarded to a redirect target.
private nonisolated final class LegacyMediaSession: NSObject, URLSessionTaskDelegate, Sendable {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: LegacyMediaSession(), delegateQueue: nil)
    }()

    static let fetch: LegacyMediaImporter.Fetch = { try await session.download(for: $0) }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Clear files belong to one running process and are removed on each exit path.
/// After a crash, clean up that process's files on the next import, leaving live jobs alone.
private nonisolated enum LegacyMediaScratch {
    #if os(macOS)
    // Use the proof's isolated home, even when Foundation ignores TMPDIR.
    private static let base = URL.cachesDirectory.appending(path: "LegacyMediaOpen", directoryHint: .isDirectory)
    #else
    private static let base = URL.temporaryDirectory.appending(path: "LegacyMediaOpen", directoryHint: .isDirectory)
    #endif
    private static let folder = base.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    static func path(for suffix: String) throws -> URL {
        let manager = FileManager.default
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        for previous in try manager.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        where previous.lastPathComponent != folder.lastPathComponent {
            try? manager.removeItem(at: previous)
        }
        return folder.appending(path: UUID().uuidString).appendingPathExtension(suffix)
    }
}
