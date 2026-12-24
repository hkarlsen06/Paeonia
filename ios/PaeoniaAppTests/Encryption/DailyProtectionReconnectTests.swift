import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

// One transport serves both tests.
@Suite(.serialized)
nonisolated struct DailyProtectionReconnectTests {
    typealias Row = [String: Any]

    @Test func anAnswerThisPhoneSavedOverIsNeverShared() async throws {
        let (owner, _) = try EncryptionFixture.makePair()
        let expected = try owner.requireIdentity()
        let version = UUID()
        let replaced = UUID()
        let personal = try owner.sealText("The first wording", for: ContentBinding(
            "first_day_answer", object: version.encryptionID, revision: replaced.encryptionID, audience: .personal
        ))
        let gift: Row = [
            "couple_id": try #require(expected.coupleID).uuidString,
            "partner_user_id": try #require(expected.partnerID).uuidString,
            "question_version_id": version.uuidString, "answer_revision": replaced.uuidString,
            "answer_id": UUID().uuidString, "instance_id": UUID().uuidString, "answer_text": personal,
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GiftTransport.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://gift.test")), session: session, encryption: owner,
            tokenProvider: { "test" }
        )
        GiftTransport.reset(pending: try JSONSerialization.data(withJSONObject: ["status": "success", "value": gift]))
        defer { GiftTransport.reset(pending: nil) }

        // The envelope is this person's own and opens. Only this phone knows a later save replaced it.
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await client.grantFirstDayAnswer(replaced: { owner in owner == expected.userID ? [replaced] : [] })
        }
        #expect(try GiftTransport.messages().compactMap { $0["path"] as? String } == [
            "firstDay:get_pending_first_day_answer",
        ])
    }

    @Test func aReconnectPublishesOnlyThePersonalAnswerRewrappedForTheVerifiedPair() async throws {
        let (owner, partner) = try EncryptionFixture.makePair()
        let expected = try owner.requireIdentity()
        let version = UUID()
        let revision = UUID()
        let answer = UUID()
        let instance = UUID()
        let marker = "I kept the ticket from our first trip"
        let personal = try owner.sealText(marker, for: ContentBinding(
            "first_day_answer", object: version.encryptionID, revision: revision.encryptionID, audience: .personal
        ))
        let gift: Row = [
            "couple_id": try #require(expected.coupleID).uuidString,
            "partner_user_id": try #require(expected.partnerID).uuidString,
            "question_version_id": version.uuidString, "answer_revision": revision.uuidString,
            "answer_id": answer.uuidString, "instance_id": instance.uuidString, "answer_text": personal,
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GiftTransport.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://gift.test")), session: session, encryption: owner,
            tokenProvider: { "test" }
        )
        let reply = try JSONSerialization.data(withJSONObject: ["status": "success", "value": gift])
        GiftTransport.reset(pending: reply)
        defer { GiftTransport.reset(pending: nil) }
        try await client.grantFirstDayAnswer()
        try await client.grantFirstDayAnswer()
        let requests = try GiftTransport.messages()
        try #require(requests.count == 3)
        let sent = try #require(requests[1]["args"] as? Row)
        let wire = try #require(sent["p_text"] as? String)
        #expect(wire.hasPrefix("p1.g.") && wire != personal)
        let binding = ContentBinding("daily_text", object: answer.encryptionID + ":" + instance.encryptionID,
                                     revision: revision.encryptionID, audience: .gated)
        #expect(try partner.openText(wire, for: binding, author: expected.userID) == marker)
        try checkRequests(requests, marker: marker, personal: personal)
    }

    private func checkRequests(_ requests: [Row], marker: String, personal: String) throws {
        #expect(requests.compactMap { $0["path"] as? String } == [
            "firstDay:get_pending_first_day_answer", "firstDay:grant_first_day_answer",
            "firstDay:get_pending_first_day_answer",
        ])
        let args = try #require(requests[1]["args"] as? Row)
        #expect(Set(args.keys) == [
            "p_couple_id", "p_partner_user_id", "p_instance_id", "p_answer_id", "p_answer_revision", "p_text",
        ])
        let data = try JSONSerialization.data(withJSONObject: requests, options: [.withoutEscapingSlashes])
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains(marker) && !text.contains(personal))
    }
}

/// Replies once with a pending gift. A second query returns null after the grant.
nonisolated private final class GiftTransport: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var pending: Data?
        var requests: [Data] = []
    }

    private static let state = Mutex(State())

    static func reset(pending: Data?) {
        state.withLock { $0 = State(pending: pending) }
    }

    static func messages() throws -> [[String: Any]] {
        try state.withLock { $0.requests }.map { data in
            try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: nil
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let data = requestBody()
        let reply = Self.state.withLock { state -> Data in
            state.requests.append(data)
            if url.lastPathComponent == "query", let pending = state.pending { return pending }
            state.pending = nil
            return Data(#"{"status":"success","value":null}"#.utf8)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }
            result.append(bytes, count: count)
        }
        return result
    }
}
