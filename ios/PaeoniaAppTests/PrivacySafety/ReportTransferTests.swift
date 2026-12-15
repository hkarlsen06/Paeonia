import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

struct ReportTransferTests {
    @Test func lostReportResponseRetriesOnlyTheSameSubmittedAttachment() async throws {
        let (owner, _) = try EncryptionFixture.makePair()
        let user = try owner.requireOnlineIdentity().userID
        let target = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReportTransfer.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://report.test")), session: session, encryption: owner,
            tokenProvider: { "synthetic" }
        )
        let gateway = LivePrivacySafetyGateway(client: client, isSignedIn: { true })
        let marker = Data("synthetic selected file bytes".utf8)
        let file = try ReportEvidenceItem.File(sourceAssetID: UUID(), kind: .photo, mimeType: "image/png", data: marker)
        let item = ReportEvidenceItem(content: .file(file))
        let evidence = ReportEvidence(
            revision: UUID(), items: [item], unavailableCount: 0, source: .init(userID: user, target: target)
        )
        let draft = PrivacyReportSubmission.Draft(
            target: target, reason: .other, note: nil, blockPartner: false, evidence: evidence
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let submission = PrivacyReportSubmission(draft: draft, operation: operation)
        ReportTransfer.reset()
        defer { ReportTransfer.reset() }
        await #expect(throws: (any Error).self) { try await gateway.submitReportAndLeave(submission) }
        #expect(try await gateway.submitReportAndLeave(submission) == ReportTransfer.id)
        try verify(ReportTransfer.record(), marker: marker)
        var changed = evidence
        changed.source = .init(userID: UUID(), target: target)
        let other = PrivacyReportSubmission.Draft(
            target: target, reason: .other, note: nil, blockPartner: false, evidence: changed
        )
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await gateway.submitReportAndLeave(.init(draft: other, operation: operation))
        }
        #expect(ReportTransfer.record().requests.count == 3)
    }

    private func verify(_ observed: ReportTransfer.State, marker: Data) throws {
        let requests = try observed.requests.map { data in
            try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        #expect(requests.compactMap { $0["path"] as? String } == [
            "reports:create_report_evidence_upload",
            "reports:submit_leave_and_report",
            "reports:submit_leave_and_report",
        ])
        let selections = try requests.dropFirst().map { message in
            let args = try #require(message["args"] as? [String: Any])
            let row = try #require((args["p_evidence"] as? [[String: Any]])?.first)
            return try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        }
        try #require(selections.count == 2 && selections.first == selections.last)
        let retained = try #require(JSONSerialization.jsonObject(with: selections[0]) as? [String: Any])
        let opening = try #require(retained["opening"] as? String)
        let digest = try #require(retained["sha256"] as? String)
        let issuance = try #require(String(bytes: observed.requests[0], encoding: .utf8))
        #expect(!issuance.contains(opening) && !issuance.contains(digest))
        #expect(observed.uploads.count == 1)
        let upload = try #require(observed.uploads.first)
        #expect(upload.0.hasPrefix("application/vnd.paeonia.report1."))
        #expect(!upload.0.contains(opening) && !upload.0.contains(digest))
        #expect(!upload.1.contains(marker))
        #expect(upload.1.count == marker.count + 28)
        #expect(SHA256.hash(data: upload.1).paeoniaHexString == retained["ciphertext_sha256"] as? String)
    }
}

nonisolated private final class ReportTransfer: URLProtocol, @unchecked Sendable {
    struct State: Sendable {
        var requests: [Data] = []
        var uploads: [(String, Data)] = []
    }

    static let id = UUID()
    private static let state = Mutex(State())

    static func record() -> State { state.withLock { $0 } }
    static func reset() { state.withLock { $0 = State() } }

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
        let reply = Self.state.withLock { state -> Data? in
            if url.lastPathComponent == "upload" {
                state.uploads.append((request.value(forHTTPHeaderField: "Content-Type") ?? "", data))
                return Data(#"{"storageId":"synthetic-file"}"#.utf8)
            }
            state.requests.append(data)
            switch state.requests.count {
            case 1:
                return Data(#"{"status":"success","value":{"upload_url":"https://report.test/upload"}}"#.utf8)
            case 2:
                return nil
            default:
                return Data(#"{"status":"success","value":"\#(Self.id.uuidString)"}"#.utf8)
            }
        }
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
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
