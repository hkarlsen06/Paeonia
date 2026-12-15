import Foundation
import Testing
@testable import PaeoniaApp

struct PrivacySafetyServiceTests {
    @Test func reportRequestEncodesRequiredNullRPCArguments() throws {
        let request = SubmitReportAndLeaveRequest(
            target: .conduct(userID: UUID()),
            reason: .other,
            note: nil,
            blockPartner: false,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
        )

        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["p_note"] is NSNull)
        #expect(object["p_target_aux_id"] is NSNull)
        #expect(object["p_target_kind"] as? String == "conduct")
    }

    @Test func partnerAnswerReportEncodesTheAnswerAsItsSnapshotTarget() throws {
        let answerID = UUID()
        let request = SubmitReportAndLeaveRequest(
            target: .dailyAnswer(answerID: answerID, sentAt: .now, hasMedia: true),
            reason: .harassment,
            note: nil,
            blockPartner: true,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 2)
        )

        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["p_target_kind"] as? String == "daily_answer")
        let encodedTargetID = try #require(object["p_target_id"] as? String)
        #expect(UUID(uuidString: encodedTargetID) == answerID)
    }

    @Test func requestListSkipsRowsThisVersionCannotRead() throws {
        let json = """
        [
          {"id": "\(UUID().uuidString)", "request_kind": "access", "status": "submitted",
           "requested_at": "2026-03-01T10:00:00.000Z", "visible_status_message": null},
          {"id": "\(UUID().uuidString)", "request_kind": "deletion", "status": "submitted",
           "requested_at": "2026-03-02T10:00:00.000Z", "visible_status_message": null},
          {"id": "\(UUID().uuidString)", "request_kind": "export", "status": "archived",
           "requested_at": "2026-03-03T10:00:00.000Z", "visible_status_message": null},
          {"id": "\(UUID().uuidString)", "request_kind": "correction", "status": "completed",
           "requested_at": "2026-03-04T10:00:00.000Z", "visible_status_message": "Done"}
        ]
        """

        let list = try PaeoniaConvexClient.decoder.decode(
            PrivacyRequestRemoteRows.self,
            from: Data(json.utf8)
        )

        // Access and export requests no longer exist, so old rows of those kinds are skipped.
        #expect(list.rows.map(\.requestKind) == [.correction])
        #expect(list.rows.map(\.status) == [.completed])
        #expect(list.rows.last?.visibleStatusMessage == "Done")
    }

    @Test func onlySelfHarmAndThreatsPointToEmergencyHelp() {
        let reasons = PrivacyReportReason.allCases.filter(\.suggestsEmergencyHelp)

        #expect(Set(reasons) == [.selfHarm, .threat])
    }

    @Test func activeRequestIsReusedInsteadOfCreatingDuplicate() async throws {
        let activeRow = makePrivacyRemoteRequest(kind: .correction, status: .processing)
        let gateway = PrivacyFakeGateway(rows: [activeRow])
        let service = PrivacySafetyService(gateway: gateway)

        let outcome = try await service.submitPrivacyRequest(kind: .correction, requesterNote: nil)

        #expect(outcome == .alreadyActive(activeRow.request))
        #expect(await gateway.createCallCount == 0)
    }

    @Test func terminalRequestAllowsNewRequest() async throws {
        let oldRow = makePrivacyRemoteRequest(kind: .correction, status: .completed)
        let createdRow = makePrivacyRemoteRequest(
            kind: .correction,
            status: .submitted,
            requestedAt: Date(timeIntervalSince1970: 20)
        )
        let gateway = PrivacyFakeGateway(rows: [oldRow], createdRow: createdRow)
        let service = PrivacySafetyService(gateway: gateway)

        let outcome = try await service.submitPrivacyRequest(kind: .correction, requesterNote: nil)

        #expect(outcome == .created(createdRow.request))
        #expect(await gateway.createCallCount == 1)
    }

    @Test func reportSubmissionTrimsNoteAndForwardsExplicitBlockChoice() async throws {
        let gateway = PrivacyFakeGateway()
        let service = PrivacySafetyService(gateway: gateway)
        let partnerID = UUID()
        let operation = SyncClientOperation(
            id: UUID(),
            clientID: UUID(),
            clientSequence: 7,
            localCreatedAt: Date(timeIntervalSince1970: 30)
        )

        let draft = PrivacyReportSubmission.Draft(
            target: .conduct(userID: partnerID), reason: .privacy, note: "  Shared a private photo  ",
            blockPartner: false, evidence: .none
        )
        _ = try await service.submitReportAndLeave(.init(draft: draft, operation: operation))

        let submission = await gateway.lastReportSubmission
        #expect(submission?.draft.target == .conduct(userID: partnerID))
        #expect(submission?.draft.reason == .privacy)
        #expect(submission?.draft.note == "Shared a private photo")
        #expect(submission?.draft.blockPartner == false)
        #expect(submission?.operation == operation)
    }
}

@MainActor
struct PrivacySafetyViewModelTests {
    @Test func correctionRequiresUsefulDetailsBeforeCallingService() async {
        let service = PrivacyFakeService()
        let viewModel = PrivacySafetyViewModel(service: service)

        let didSubmit = await viewModel.submitRequest(kind: .correction, requesterNote: "   ")

        #expect(didSubmit == false)
        #expect(viewModel.notice == .correctionDetailsRequired)
        #expect(await service.privacyRequestCallCount == 0)
    }
}

@MainActor
struct ReportAndLeaveViewModelTests {
    @Test func anEditedFieldWithTheSameIDRequiresFreshConsent() async {
        let original = ReportEvidenceItem(content: .text(field: "body", text: "before"))
        let edited = ReportEvidenceItem(content: .text(field: "body", text: "after"))
        let replacement = ReportEvidence(revision: UUID(), items: [edited], unavailableCount: 0)
        let service = PrivacyFakeService(
            evidence: ReportEvidence(revision: UUID(), items: [original], unavailableCount: 0),
            changedEvidence: replacement
        )
        let model = ReportAndLeaveViewModel(service: service, operationProvider: PrivacyIncrementingOperationProvider())
        let target = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: false)
        model.selectedReason = .privacy
        await model.loadEvidence(target: target)
        #expect(model.selectedEvidence.items.isEmpty)
        model.selectedEvidenceIDs = [original.id]
        #expect(model.selectedEvidence.items == [original])
        #expect(await model.submit(target: target) == false)
        #expect(model.notice == .evidenceChanged)
        #expect(model.evidenceState == .loaded(replacement))
        #expect(edited.id == original.id)
        #expect(model.selectedEvidenceIDs.isEmpty)
        #expect(model.selectedEvidence.items.isEmpty)

        model.selectedEvidenceIDs = [edited.id]
        #expect(await model.submit(target: target))
        #expect(await service.lastReportSubmission?.draft.evidence == replacement)
        #expect(model.evidenceState == .loaded(.none))
        let operations = await service.reportOperations
        #expect(operations.count == 2 && operations.first != operations.last)
    }

    @Test func withdrawingASelectionAfterAnUncertainReplyCannotRetryThePreviousDisclosure() async {
        let item = ReportEvidenceItem(content: .text(field: "body", text: "selected"))
        let service = PrivacyFakeService(
            failFirstReport: true, evidence: .init(revision: UUID(), items: [item], unavailableCount: 0)
        )
        let model = ReportAndLeaveViewModel(service: service, operationProvider: PrivacyIncrementingOperationProvider())
        let target = PrivacyReportTarget.threadMessage(messageID: UUID(), sentAt: .now, hasMedia: false)
        model.selectedReason = .privacy
        await model.loadEvidence(target: target)
        model.selectedEvidenceIDs = [item.id]
        #expect(await model.submit(target: target) == false)
        model.selectedEvidenceIDs = []
        #expect(await model.submit(target: target))
        let operations = await service.reportOperations
        #expect(operations.count == 2 && operations.first != operations.last)
        #expect(await service.lastReportSubmission?.draft.evidence.items == [])
    }

    @Test func successfulReportUsesCurrentPartnerAndDoesNotSurpriseBlock() async {
        let service = PrivacyFakeService()
        let operationProvider = PrivacyFixedOperationProvider()
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: operationProvider
        )
        let partnerID = UUID()
        viewModel.selectedReason = .harassment
        viewModel.note = "Repeated unwanted messages"

        let didSubmit = await viewModel.submit(target: .conduct(userID: partnerID))

        #expect(didSubmit)
        #expect(viewModel.didSubmit)
        #expect(viewModel.notice == nil)
        #expect(viewModel.isSubmitting == false)
        let submission = await service.lastReportSubmission
        #expect(submission?.draft.target == .conduct(userID: partnerID))
        #expect(submission?.draft.blockPartner == false)
        #expect(submission?.operation == operationProvider.operation)
    }

    @Test func secondReportIsBlockedAfterASuccessfulOne() async {
        let service = PrivacyFakeService()
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: PrivacyIncrementingOperationProvider()
        )
        let target = PrivacyReportTarget.conduct(userID: UUID())
        viewModel.selectedReason = .harassment

        #expect(await viewModel.submit(target: target))
        #expect(viewModel.didSubmit)
        #expect(viewModel.canSubmit == false)
        #expect(viewModel.prepareConfirmation() == false)

        #expect(await viewModel.submit(target: target) == false)
        #expect(await service.reportOperations.count == 1)
    }

    @Test func secondReportIsBlockedWhileTheFirstIsStillSending() async {
        let service = PrivacyGatedReportService()
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: PrivacyIncrementingOperationProvider()
        )
        let target = PrivacyReportTarget.conduct(userID: UUID())
        viewModel.selectedReason = .abuse

        let firstSubmission = Task { await viewModel.submit(target: target) }
        while !viewModel.isSubmitting {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(viewModel.canSubmit == false)
        #expect(await viewModel.submit(target: target) == false)

        await service.release()
        #expect(await firstSubmission.value)
        #expect(await service.reportCallCount == 1)
        #expect(viewModel.didSubmit)
    }

    @Test func explicitBlockChoiceIsForwarded() async {
        let service = PrivacyFakeService()
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: PrivacyFixedOperationProvider()
        )
        viewModel.selectedReason = .threat
        viewModel.blockPartner = true

        let didSubmit = await viewModel.submit(target: .conduct(userID: UUID()))

        #expect(didSubmit)
        #expect(await service.lastReportSubmission?.draft.blockPartner == true)
    }

    @Test func retryAfterLostResponseReusesIdempotencyOperation() async {
        let service = PrivacyFakeService(failFirstReport: true)
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: PrivacyIncrementingOperationProvider()
        )
        let partnerID = UUID()
        viewModel.selectedReason = .privacy
        viewModel.note = "  Shared private details  "

        #expect(await viewModel.submit(target: .conduct(userID: partnerID)) == false)
        #expect(await viewModel.submit(target: .conduct(userID: partnerID)) == true)

        let operations = await service.reportOperations
        #expect(operations.count == 2)
        #expect(operations.first == operations.last)
    }

    @Test func changedReportDraftUsesANewIdempotencyOperation() async {
        let service = PrivacyFakeService(failFirstReport: true)
        let viewModel = ReportAndLeaveViewModel(
            service: service,
            operationProvider: PrivacyIncrementingOperationProvider()
        )
        let partnerID = UUID()
        viewModel.selectedReason = .other
        viewModel.note = "First description"

        #expect(await viewModel.submit(target: .conduct(userID: partnerID)) == false)
        viewModel.note = "Corrected description"
        #expect(await viewModel.submit(target: .conduct(userID: partnerID)) == true)

        let operations = await service.reportOperations
        #expect(operations.count == 2)
        #expect(operations.first != operations.last)
    }
}
