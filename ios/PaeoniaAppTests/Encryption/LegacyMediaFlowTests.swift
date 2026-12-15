import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

#if DEBUG
struct LegacyMediaFlowTests {
    @Test func aDamagedReadbackLeavesTheSourceAndRetryReusesTheVerifiedUpload() async throws {
        let server = try LegacyMediaServer(photo: EncryptedMediaTests.photo())
        defer { server.removeFiles() }
        let first = try server.importer()
        await #expect(throws: (any Error).self) { try await first.run() }
        #expect(server.calls == [
            "legacyMedia:discover", "legacyMedia:reserve", "source", "upload", "legacyMedia:stage", "check"
        ])
        let retry = try server.importer()
        #expect(try await retry.run() == 2)
        #expect(server.calls.suffix(5) == [
            "legacyMedia:discover", "legacyMedia:reserve", "source", "check", "legacyMedia:commit"
        ])
        #expect(server.calls.filter { $0 == "upload" }.count == 1)
        #expect(server.calls.filter { $0 == "legacyMedia:commit" }.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.folder.path).isEmpty)
    }

    @Test(arguments: [LegacyMediaServer.Failure.transient, .changedSource, .wrongOwner, .revoked])
    fileprivate func aTransportOrIdentityFailureMustNeverBeCountedAsUnsupported(
        _ failure: LegacyMediaServer.Failure
    ) async throws {
        let server = try LegacyMediaServer(photo: EncryptedMediaTests.photo(), failure: failure)
        defer { server.removeFiles() }
        let importer = try server.importer()
        await #expect(throws: (any Error).self) { try await importer.run() }
        #expect(!server.calls.contains("upload"))
        #expect(!server.calls.contains("legacyMedia:commit"))
        if failure == .wrongOwner { #expect(!server.calls.contains("source")) }
    }

    @Test func unrepresentableButUnchangedPhotoCountsSeparatelyFromTransportFailures() async throws {
        let server = try LegacyMediaServer(photo: Data("a damaged legacy image".utf8))
        defer { server.removeFiles() }
        let importer = try server.importer()
        #expect(try await importer.run() == 3)
        #expect(server.calls == ["legacyMedia:discover", "legacyMedia:reserve", "source"])
    }
}

/// URLProtocol covers the production Convex encoder and file POST. The two downloads use a
/// local transport with the same challenges as the owner-only HTTP route.
private final class LegacyMediaServer: @unchecked Sendable {
    enum Failure: Sendable {
        case firstReadback, transient, changedSource, wrongOwner, revoked
    }
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let failure: Failure
    private let photo: Data
    private let host = "migration-\(UUID().encryptionID).test"
    private let ticket = UUID().encryptionID
    private let asset = UUID().encryptionID
    private let version = String(repeating: "a", count: 64)
    private let sourceNonce = UUID().encryptionID
    private let checkNonce = UUID().encryptionID
    private let alice: PaeoniaEncryption
    private let lock = NSLock()
    private var history: [String] = []
    private var uploaded: Data?
    private var staged: [String: Any]?

    var calls: [String] { lock.withLock { history } }

    init(photo: Data, failure: Failure = .firstReadback) throws {
        self.photo = photo
        self.failure = failure
        self.alice = try EncryptionFixture.makePair().alice
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: folder)
    }

    func importer() throws -> LegacyMediaImporter {
        let base = try #require(URL(string: "http://\(host):4321"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaStubURLProtocol.self]
        MediaStubURLProtocol.register(host: host) { [weak self] request in
            try? self?.reply(request)
        }
        let client = PaeoniaConvexClient(
            deploymentURL: base, session: URLSession(configuration: config), encryption: alice,
            tokenProvider: { "owner-session" }
        )
        return try LegacyMediaImporter(
            client: client, staging: LegacyMediaStaging(directory: folder), fetch: { [self] in try download($0) }
        )
    }

    private func reply(_ request: MediaStubRequest) throws -> Data {
        if request.path == "/upload" {
            #expect(request.contentType == "application/octet-stream")
            #expect(!request.body.contains(photo))
            lock.withLock {
                history.append("upload")
                uploaded = request.body
            }
            return Data(#"{"storageId":"uploaded-id"}"#.utf8)
        }
        let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let path = try #require(body["path"] as? String)
        let args = try #require(body["args"] as? [String: Any])
        let proof = try #require(args["proof"] as? String)
        let header = try alice.inspect(proof)
        #expect(header.binding.kind == "legacy_import")
        lock.withLock { history.append(path) }
        let response: Any
        switch path {
        case "legacyMedia:discover":
            response = ["items": [["asset_id": asset, "version": version]], "unsupported": 2] as [String: Any]
        case "legacyMedia:reserve":
            #expect(header.binding.object == "media-reserve:\(asset):\(version)")
            response = try reservation()
        case "legacyMedia:stage":
            try recordUpload(args)
            response = NSNull()
        case "legacyMedia:commit":
            let digest = try #require(lock.withLock { staged?["sha256"] as? String })
            let receipt = LegacyMediaDigest.text([asset, checkNonce, digest].joined(separator: "\n"))
            #expect(header.binding.object == "media-commit:\(ticket):\(receipt)")
            #expect(args["challenge"] as? String == checkNonce)
            response = NSNull()
        default:
            throw ContentProtectionError.wrongContext
        }
        return try JSONSerialization.data(withJSONObject: ["status": "success", "value": response])
    }

    private let parent = UUID().encryptionID
    private let operation = UUID().encryptionID
    private func reservation() throws -> [String: Any] {
        let owner = try alice.requireIdentity().userID.encryptionID
        let source: [String: Any] = [
            "id": asset, "owner_user_id": failure == .wrongOwner ? UUID().encryptionID : owner,
            "reserved_parent_id": parent, "reserved_by_client_operation_id": operation,
            "reserved_parent_kind": "story", "upload_purpose": "story_photo", "media_type": "image",
            "personal": false, "share_profile": false, "width": 20, "height": 10,
            "sha256": SHA256.hash(data: photo).paeoniaHexString, "byte_size": photo.count,
            "mime_type": "image/jpeg", "file_extension": "jpg", "accessibility_text": "private text"
        ]
        var result: [String: Any] = ["ticket": ticket, "version": version, "source": source]
        if let staged = lock.withLock({ self.staged }) { result["staged"] = staged }
        else { result["upload_url"] = "https://\(host)/upload" }
        return result
    }

    private func recordUpload(_ args: [String: Any]) throws {
        let data = try #require(lock.withLock { uploaded })
        let descriptor = try #require(args["encrypted_descriptor"] as? String)
        #expect(try alice.inspect(descriptor).imported)
        #expect(args["ticket"] as? String == ticket)
        #expect(args["storage_id"] as? String == "uploaded-id")
        #expect(args["sha256"] as? String == SHA256.hash(data: data).paeoniaHexString)
        #expect(args["byte_size"] as? Int == data.count)
        let values = try JSONSerialization.data(withJSONObject: args)
        for marker in [SHA256.hash(data: photo).paeoniaHexString, "image/jpeg", "private text"] {
            #expect(!values.contains(Data(marker.utf8)))
        }
        lock.withLock { staged = args }
    }

    private func download(_ request: URLRequest) throws -> (URL, URLResponse) {
        let url = try #require(request.url)
        #expect(url.port == 4_322 && url.path == "/legacy-media" && url.query == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer owner-session")
        #expect(request.value(forHTTPHeaderField: "X-Paeonia-Ticket") == ticket)
        let phase = try #require(request.value(forHTTPHeaderField: "X-Paeonia-Phase"))
        let proof = try #require(request.value(forHTTPHeaderField: "X-Paeonia-Proof"))
        let source = phase == "source"
        let digest = try source ? version : #require(lock.withLock { staged?["sha256"] as? String })
        #expect(try alice.inspect(proof).binding.object == "media-\(phase):\(ticket):\(digest)")
        lock.withLock { history.append(phase) }
        if failure == .transient { throw URLError(.networkConnectionLost) }
        if failure == .revoked { alice.lock() }
        var bytes = try source ? photo : #require(lock.withLock { uploaded })
        let firstCheck = calls.filter { $0 == "check" }.count == 1
        if failure == .changedSource || (!source && firstCheck && failure == .firstReadback) { bytes[0] ^= 1 }
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let headers = ["X-Paeonia-Challenge": source ? sourceNonce : checkNonce]
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
        try bytes.write(to: file)
        return (file, response)
    }
}
#endif
