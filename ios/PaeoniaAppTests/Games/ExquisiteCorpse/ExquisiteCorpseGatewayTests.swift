import Foundation
import Testing
@testable import PaeoniaApp

/// What `LiveExquisiteCorpseGateway` sends and reads. The names and the keys are the contract with
/// `backend/convex/exquisiteCorpse.ts`, so a wrong spelling would only show as a refusal on a device.
/// The stub keeps one shared handler, so these tests run one at a time.
@Suite(.serialized)
struct ExquisiteCorpseGatewayTests {
    private typealias Fixture = ExquisiteCorpseFixture

    private let operation = SyncClientOperation(
        id: UUID(uuidString: "0A0A0A0A-0000-4000-8000-000000000001") ?? UUID(),
        clientID: UUID(uuidString: "0A0A0A0A-0000-4000-8000-000000000002") ?? UUID(),
        clientSequence: 42,
        localCreatedAt: Fixture.now
    )

    // MARK: Sending a part

    @Test func aPartSendsEveryIdAndTheOperation() async throws {
        let recorder = CorpseRequestRecorder()
        CorpseStubURLProtocol.handler = { request in
            recorder.record(request)
            return Data(Self.submitAnswer.utf8)
        }
        let head = Fixture.queuedPart(figure: 2, partIndex: 0, idea: Fixture.idea("a grandma"))
        let pair = try EncryptionFixture.makePair()

        let result = try await Self.makeGateway(encryption: pair.alice).submitExquisiteCorpsePart(
            head,
            drawingAssetID: Fixture.drawingAssetID,
            stripAssetID: Fixture.stripAssetID,
            operation: operation
        )

        #expect(result.partID.uuidString == "66666666-6666-4666-8666-666666666666")
        #expect(!result.figureFinished)
        let request = try #require(recorder.last)
        #expect(request.url?.path == "/api/mutation")
        let body = try Self.body(of: request)
        #expect(body["path"] as? String == "exquisiteCorpse:submit_exquisite_corpse_part")
        let args = try #require(body["args"] as? [String: Any])
        #expect(args["p_game_id"] as? String == head.gameID.uuidString)
        #expect(args["p_figure_id"] as? String == head.figureID.uuidString)
        #expect(args["p_part_id"] as? String == head.partID.uuidString)
        #expect(args["p_part_index"] as? Int == 0)
        #expect(args["p_drawing_media_asset_id"] as? String == Fixture.drawingAssetID.uuidString)
        #expect(args["p_strip_media_asset_id"] as? String == Fixture.stripAssetID.uuidString)
        let object = head.figureID.encryptionID + ":" + head.partID.encryptionID + ":0"
        for (field, kind, value) in [
            ("p_idea_id", "creature_idea_id", "idea-a-grandma"), ("p_idea_text", "creature_idea", "a grandma"),
        ] {
            let wire = try #require(args[field] as? String)
            let binding = ContentBinding(kind, object: object, revision: operation.id.encryptionID, audience: .gated)
            let opened = try pair.bob.openText(wire, for: binding, author: pair.alice.requireIdentity().userID)
            #expect(opened.trimmingCharacters(in: .whitespaces) == value)
            #expect(!wire.contains(value))
        }
        #expect(args["p_client_operation_id"] as? String == operation.id.uuidString)
        #expect(args["p_client_id"] as? String == operation.clientID.uuidString)
        #expect(args["p_client_sequence"] as? Int == 42)
        #expect(args["p_local_created_at"] is String)
    }

    @Test func theFeetLeaveOutTheStripAndAMissingIdea() async throws {
        let recorder = CorpseRequestRecorder()
        CorpseStubURLProtocol.handler = { request in
            recorder.record(request)
            return Data(Self.submitAnswer.utf8)
        }
        let feet = Fixture.queuedPart(figure: 1, partIndex: 3)

        _ = try await Self.makeGateway().submitExquisiteCorpsePart(
            feet,
            drawingAssetID: Fixture.drawingAssetID,
            stripAssetID: nil,
            operation: operation
        )

        let body = try Self.body(of: #require(recorder.last))
        let args = try #require(body["args"] as? [String: Any])
        #expect(args["p_part_index"] as? Int == 3)
        #expect(args["p_strip_media_asset_id"] == nil)
        #expect(args["p_idea_id"] == nil)
    }

    // MARK: The rest

    @Test func theStateIsAQueryOfTheScreensFunction() async throws {
        let recorder = CorpseRequestRecorder()
        let pair = try EncryptionFixture.makePair()
        let identity = try pair.alice.requireIdentity()
        let state = try Self.stateAnswer(identity: identity)
        CorpseStubURLProtocol.handler = { request in
            recorder.record(request)
            return Data(state.utf8)
        }

        let loaded = try await Self.makeGateway(encryption: pair.alice).loadExquisiteCorpse()

        #expect(loaded.userID == identity.userID)
        #expect(loaded.game == nil)
        let request = try #require(recorder.last)
        #expect(request.url?.path == "/api/query")
        let body = try Self.body(of: request)
        #expect(body["path"] as? String == "exquisiteCorpse:get_exquisite_corpse")
    }

    @Test func aLaterPageSendsTheCursorAndTheStarredFilter() async throws {
        let recorder = CorpseRequestRecorder()
        CorpseStubURLProtocol.handler = { request in
            recorder.record(request)
            if recorder.all.count > 1 {
                return Data(#"{"status":"success","value":{"figures":[],"next_before_figure_number":null}}"#.utf8)
            }
            return Data(#"{"status":"success","value":{"figures":[],"next_before_figure_number":4}}"#.utf8)
        }

        let pair = try EncryptionFixture.makePair()
        let page = try await Self.makeGateway(encryption: pair.alice).loadExquisiteCorpseHistory(
            starredOnly: true,
            beforeFigureNumber: 9,
            limit: 30
        )

        #expect(page.nextBeforeFigureNumber == nil)
        #expect(page.figures.isEmpty)
        let cursors = try recorder.all.map { request in
            let body = try Self.body(of: request)
            let args = try #require(body["args"] as? [String: Any])
            #expect(args["p_starred_only"] as? Bool == true)
            #expect(args["p_limit"] as? Int == 30)
            return try #require(args["p_before_figure_number"] as? Int)
        }
        #expect(cursors == [9, 4])
    }

    // MARK: Helpers

    private static func stateAnswer(identity: EncryptionIdentity) throws -> String {
        let couple = try #require(identity.coupleID)
        let partner = try #require(identity.partnerID)
        return """
        {"status":"success","value":{"user_id":"\(identity.userID)","partner_user_id":"\(partner)",\
        "couple_id":"\(couple)","data_epoch":"","game":null,"current_figure":null,\
        "recent_figures":[],"ideas":[]}}
        """
    }

    private static let submitAnswer = """
    {"status":"success","value":{"figure_id":"55555555-5555-4555-8555-555555555555",\
    "part_id":"66666666-6666-4666-8666-666666666666","part_index":0,"figure_finished":false,\
    "created_at":"2026-10-13T10:00:00.123Z"}}
    """

    private static func makeGateway(encryption: PaeoniaEncryption = .shared) -> LiveExquisiteCorpseGateway {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CorpseStubURLProtocol.self]
        let client = PaeoniaConvexClient(
            deploymentURL: URL(string: "https://convex.test") ?? URL(fileURLWithPath: "/"),
            session: URLSession(configuration: configuration),
            encryption: encryption,
            tokenProvider: { "token" }
        )
        return LiveExquisiteCorpseGateway(client: client)
    }

    private static func body(of request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.corpseBodyData) as? [String: Any])
    }
}

private extension URLRequest {
    /// URLSession moves `httpBody` into a stream before it reaches a URLProtocol.
    var corpseBodyData: Data {
        if let httpBody {
            return httpBody
        }
        guard let stream = httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class CorpseRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var all: [URLRequest] {
        lock.withLock { requests }
    }

    var last: URLRequest? {
        lock.withLock { requests.last }
    }

    func record(_ request: URLRequest) {
        lock.withLock { requests.append(request) }
    }
}

// URLProtocol requires `class` members, so the static-over-class rule cannot apply here.
// swiftlint:disable static_over_final_class
private final class CorpseStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Data)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: handler(request))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
// swiftlint:enable static_over_final_class
