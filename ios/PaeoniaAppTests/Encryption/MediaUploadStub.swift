import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// A stubbed backend. Each instance gets its own host, so parallel tests do not
/// share recorded requests.
final class MediaUploadStub: @unchecked Sendable {
    static let recording = Data([0, 0, 0, 24]) + Data("ftypM4A 0000isommp42".utf8)
    let ownerUserID: UUID
    let coupleID: UUID
    let alice: PaeoniaEncryption
    let bob: PaeoniaEncryption
    private let fallback = UUID()
    var mediaAssetID: UUID { (reserveArgs["p_media_asset_id"] as? String).flatMap(UUID.init(uuidString:)) ?? fallback }
    let host = "stub-\(UUID().uuidString.lowercased()).test"
    private let lock = NSLock()
    private var labels: [String] = []
    private var uploaded: Data?
    private var uploadType: String?
    private var reserve: [String: Any] = [:]
    private var finalize: [String: Any] = [:]
    private var uploadsFail = false
    private var reservationsFail = false
    private var finalizationAttempts: [Data] = []
    private var lostFinalReply: (@Sendable () -> Void)?
    private var finalizedReservation = false
    private var finalizedAssets: Set<String>?
    private var nextRefusal: (code: String, message: String)?
    private var reservationRefusal: (code: String, message: String)?
    private var transferPage = #"{"items":[],"cursor":null}"#
    private var grant: [String: Any] = [:]
    private var uploadGate: (@Sendable () -> Void)?
    private let widgetResponse: (@Sendable (String, [String: Any]) -> Data?)?

    /// Runs on the loading thread before each upload is answered, so a test can hold one in flight.
    var beforeUpload: (@Sendable () -> Void)? {
        get { lock.withLock { uploadGate } }
        set { lock.withLock { uploadGate = newValue } }
    }

    func loseNextFinalReply(_ atDisconnect: @escaping @Sendable () -> Void = {}) {
        lock.withLock { lostFinalReply = atDisconnect }
    }

    func refuseNextFinalization(code: String, message: String) {
        lock.withLock { nextRefusal = (code, message) }
    }

    func refuseReservations(code: String, message: String) {
        lock.withLock { reservationRefusal = (code, message) }
    }

    var finalizations: [Data] { lock.withLock { finalizationAttempts } }

    var grantArgs: [String: Any] { lock.withLock { grant } }

    func setTransferPage(media: EncryptedMediaReference, bounds: [String: Any]) throws {
        let row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(media))
        let json = try JSONSerialization.data(withJSONObject: ["items": [["media": row, "bounds": bounds]]])
        let page = try #require(String(data: json, encoding: .utf8))
        lock.withLock { transferPage = page }
    }

    /// While set, the reservation is a replay of one whose file is already finalized.
    var reservesFinalizedAsset: Bool {
        get { lock.withLock { finalizedReservation } }
        set { lock.withLock { finalizedReservation = newValue } }
    }

    /// From now on it knows which files it has finalized, and says so when one is reserved again.
    func rememberFinalizedAssets() { lock.withLock { finalizedAssets = [] } }

    /// While set, every upload fails as if the connection dropped.
    var failsUploads: Bool {
        get { lock.withLock { uploadsFail } }
        set { lock.withLock { uploadsFail = newValue } }
    }

    /// While set, every reservation fails as if the connection dropped.
    var failsReservations: Bool {
        get { lock.withLock { reservationsFail } }
        set { lock.withLock { reservationsFail = newValue } }
    }

    convenience init(widgetResponse: (@Sendable (String, [String: Any]) -> Data?)? = nil) throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        try self.init(alice: alice, bob: bob, widgetResponse: widgetResponse)
    }

    /// `alice` uploads and `bob` reads, with keys a test approved some other way.
    init(
        alice: PaeoniaEncryption, bob: PaeoniaEncryption,
        widgetResponse: (@Sendable (String, [String: Any]) -> Data?)? = nil
    ) throws {
        self.widgetResponse = widgetResponse
        self.alice = alice
        self.bob = bob
        let identity = try alice.requireIdentity()
        ownerUserID = identity.userID
        coupleID = try #require(identity.coupleID)
    }

    func makeClient(as encryption: PaeoniaEncryption? = nil) throws -> PaeoniaConvexClient {
        let baseURL = try #require(URL(string: "https://\(host)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        MediaStubURLProtocol.register(host: host) { [self] request in respond(to: request) }
        return PaeoniaConvexClient(
            deploymentURL: baseURL,
            session: URLSession(configuration: configuration),
            encryption: encryption ?? alice,
            tokenProvider: { "token" }
        )
    }

    var requestLabels: [String] { lock.withLock { labels } }
    var uploadedBody: Data? { lock.withLock { uploaded } }
    var uploadContentType: String? { lock.withLock { uploadType } }
    var reserveArgs: [String: Any] { lock.withLock { reserve } }
    var finalizeArgs: [String: Any] { lock.withLock { finalize } }

    func reference() throws -> EncryptedMediaReference {
        let args = finalizeArgs
        let fields = [
            "id": args["p_media_asset_id"], "owner_user_id": ownerUserID.uuidString,
            "reserved_parent_id": args["p_reserved_parent_id"],
            "reserved_by_client_operation_id": args["p_reserved_by_client_operation_id"],
            "upload_purpose": args["p_upload_purpose"], "media_type": args["p_media_type"],
            "byte_size": args["p_byte_size"], "sha256": args["p_sha256_hex"],
            "encrypted_descriptor": args["p_encrypted_descriptor"]
        ].compactMapValues { $0 }
        return try JSONDecoder().decode(
            EncryptedMediaReference.self, from: JSONSerialization.data(withJSONObject: fields)
        )
    }

    func verifyUpload(original: Data) throws {
        let uploaded = try #require(uploadedBody)
        let row = try reference()
        #expect(uploaded != original)
        #expect(row.byteSize == uploaded.count)
        #expect(row.sha256 == SHA256.hash(data: uploaded).paeoniaHexString)
        #expect(row.sha256 != SHA256.hash(data: original).paeoniaHexString)
        #expect(try EncryptedMedia.open(uploaded, reference: row, encryption: bob) == original)
    }

    private func answerUpload(_ request: MediaStubRequest) -> Data? {
        beforeUpload?()
        let fails = lock.withLock {
            labels.append("upload")
            uploaded = request.body
            uploadType = request.contentType
            return uploadsFail
        }
        return fails ? nil : Data(#"{"storageId":"kg2storage-id"}"#.utf8)
    }

    private func confirmFinalization(_ args: [String: Any]) -> Bool {
        let drop = lock.withLock {
            finalize = args
            if let data = try? JSONSerialization.data(withJSONObject: args, options: .sortedKeys) {
                finalizationAttempts.append(data)
            }
            defer { lostFinalReply = nil }
            return lostFinalReply
        }
        drop?()
        return drop == nil
    }

    private func respond(to request: MediaStubRequest) -> Data? {
        if request.path.hasPrefix("/upload") { return answerUpload(request) }
        let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        let path = body["path"] as? String ?? ""
        let args = body["args"] as? [String: Any] ?? [:]
        lock.withLock { labels.append("mutation \(path)") }
        if let widgetResponse, path.hasPrefix("widget:") ||
            path == "operationReceipts:was_committed" || path == "stories:set_note" {
            return widgetResponse(path, args)
        }

        if path == "media:create_pending_media_upload" {
            if failsReservations { return nil }
            if let refusal = lock.withLock({ reservationRefusal }) { return Self.refused(refusal) }
        }
        return reply(for: path, args: args)
    }

    private func reply(for path: String, args: [String: Any]) -> Data? {
        let value: String
        // Several files of one message reserve at the same time.
        let asset = (args["p_media_asset_id"] as? String) ?? mediaAssetID.uuidString
        switch path {
        case "media:create_pending_media_upload":
            let status = lock.withLock {
                reserve = args
                return finalizedReservation || finalizedAssets?.contains(asset) == true ? "finalized" : "pending"
            }
            value = """
            [{"media_asset_id":"\(asset)","bucket":"couple-media",
            "storage_path":"couple/asset.bin","upload_url":"https://\(host)/upload/abc",
            "upload_status":"\(status)"}]
            """
        case "media:finalize_media_upload":
            guard confirmFinalization(args) else { return nil }
            if let refusal = lock.withLock({ defer { nextRefusal = nil }; return nextRefusal }) {
                return Self.refused(refusal)
            }
            lock.withLock { _ = finalizedAssets?.insert(asset) }
            value = #"[{"media_asset_id":"\#(asset)","upload_status":"finalized"}]"#
        case "media:list_pre_pair_media":
            value = lock.withLock { transferPage }
        case "media:share_pre_pair_media":
            lock.withLock { grant = args }
            value = "null"
        case "daily:submit_daily_answer":
            value = #""\#(UUID().uuidString)""#
        default:
            value = signedURLResponse()
        }
        return Data(#"{"status":"success","value":\#(value)}"#.utf8)
    }

    private static func refused(_ refusal: (code: String, message: String)) -> Data {
        Data("""
        {"status":"error","errorMessage":"Server Error",\
        "errorData":{"code":"\(refusal.code)","message":"\(refusal.message)"}}
        """.utf8)
    }

    private func signedURLResponse() -> String {
        if let row = try? reference(), let bytes = try? JSONEncoder().encode(row),
           let json = String(data: bytes, encoding: .utf8) {
            return """
            [{"media_asset_id":"\(mediaAssetID.uuidString)","media":\(json),
            "signed_url":"https://media.paeonia.test/media?asset=1&exp=2&sig=3"}]
            """
        }
        return #"[{"signed_url":"https://media.paeonia.test/media?asset=1&exp=2&sig=3"}]"#
    }
}

struct MediaStubRequest {
    let path: String
    let contentType: String?
    let body: Data
}

final class MediaStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (MediaStubRequest) -> Data?] = [:]

    /// A handler that returns nil drops the connection.
    static func register(host: String, handler: @escaping @Sendable (MediaStubRequest) -> Data?) {
        lock.withLock { handlers[host] = handler }
    }

    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class

    override func startLoading() {
        guard let url = request.url,
              let host = url.host(),
              let handler = Self.lock.withLock({ Self.handlers[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        let stubRequest = MediaStubRequest(
            path: url.path(),
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            body: request.bodyData
        )
        guard let data = handler(stubRequest) else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension MediaUpload {
    /// An ordinary shared photo, for tests of uploads in general.
    static func memoryPhoto(parentID: UUID, coupleID: UUID, width: Int, height: Int) -> MediaUpload {
        MediaUpload(
            parentKind: "memory_media", parentID: parentID, purpose: "memory_photo", mediaType: "image",
            mimeType: "image/jpeg", fileExtension: "jpg", coupleID: coupleID, width: width, height: height
        )
    }
}
