#if DEBUG && targetEnvironment(simulator)
import CryptoKit
import Foundation
@testable import PaeoniaApp

/// The last step of app-live --review. Reporting ends the disposable couple.
@MainActor
struct EncryptedReportSession {
    private typealias Failure = SimulatorProofFailure

    private let host: URL
    private let author: UUID
    private let sent: ThreadChatMessageResponse
    private let body: String

    static func send(
        in threadID: UUID, couple: UUID, marker: String, chat: LiveThreadChatGateway, operation: SyncClientOperation
    ) async throws -> Self {
        let client = await chat.client
        let host = client.deploymentURL
        let identity = try client.encryption.requireOnlineIdentity()
        guard SimulatorProof.Journey.review.directory != nil, let port = host.port,
              host.absoluteString == "http://127.0.0.1:\(port)", identity.coupleID == couple else {
            throw Failure.handoff
        }
        // The export must still contain zero copies of the marker used for everything else.
        let body = SHA256.hash(data: Data(("report-only:" + marker).utf8)).paeoniaHexString
        let sent = try await chat.sendMessage(
            threadID: threadID,
            payload: .init(subject: .couple, coupleID: couple, threadID: threadID, body: body),
            mediaAssetIDs: [], operation: operation
        )
        guard sent.threadID == threadID else { throw Failure.stage("report thread") }
        return Self(host: host, author: identity.userID, sent: sent, body: body)
    }

    func check(using client: PaeoniaConvexClient, reporter: UUID, operation: SyncClientOperation) async throws {
        let identity = try client.encryption.requireOnlineIdentity()
        guard client.deploymentURL == host, identity.userID == reporter, identity.partnerID == author else {
            throw Failure.handoff
        }
        let chat = LiveThreadChatGateway(client: client, isSignedIn: { true })
        func page() async throws -> ThreadChatMessagePage {
            try await chat.loadMessages(threadID: sent.threadID, subjectID: ThreadChatSubject.coupleChatID, before: nil)
        }
        let before = try await page()
        guard before.messages.count == 2, let message = before.messages.first(where: { $0.id == sent.messageID }),
              message.senderUserID == author, message.body == body, !message.hasMedia else {
            throw Failure.stage("report message")
        }
        let service = PrivacySafetyService(gateway: LivePrivacySafetyGateway(client: client, isSignedIn: { true }))
        let draft = try await select(message, reporter: reporter, service: service)
        let submission = PrivacyReportSubmission(draft: draft, operation: operation)
        let ticket = try await service.submitReportAndLeave(submission)
        guard try await service.submitReportAndLeave(submission) == ticket else { throw Failure.stage("report replay") }
        let after = try await page()
        guard after.messages.isEmpty, !after.hasMore, after.oldestAt == nil else {
            throw Failure.stage("chat after reporting")
        }
    }

    private func select(
        _ message: ThreadChatMessage, reporter: UUID, service: PrivacySafetyService
    ) async throws -> PrivacyReportSubmission.Draft {
        let target = PrivacyReportTarget.threadMessage(
            messageID: message.id, sentAt: message.createdAt, hasMedia: message.hasMedia
        )
        let model = ReportAndLeaveViewModel(service: service, operationProvider: PrivacyFixedOperationProvider())
        await model.loadEvidence(target: target)
        let item = ReportEvidenceItem(content: .text(field: "body", text: body))
        guard case let .loaded(preview) = model.evidenceState,
              preview.source == .init(userID: reporter, target: target), preview.revision != nil,
              preview.revision == message.bodyRevision, preview.items == [item], preview.unavailableCount == 0,
              model.selectedEvidenceIDs.isEmpty, model.selectedEvidence.items.isEmpty, !model.blockPartner else {
            throw Failure.stage("report preview")
        }
        model.selectedEvidenceIDs.insert(item.id)
        guard model.selectedEvidence == preview else { throw Failure.stage("report selection") }
        return .init(
            target: target, reason: .other, note: nil, blockPartner: false, evidence: model.selectedEvidence
        )
    }
}
#endif
