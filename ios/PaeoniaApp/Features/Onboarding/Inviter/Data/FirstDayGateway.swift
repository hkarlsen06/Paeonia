import CoreGraphics
import Foundation

/// The calls behind the inviter's first day draft: the start date, the answer to the
/// first question, and the first drawing. A question still open after pairing can be saved
/// to the verified couple's current round.
nonisolated protocol FirstDayGateway: Sendable {
    /// Creates the draft and picks its question the first time, then returns it.
    func startDraft() async throws -> FirstDayDraft

    func setStartedOn(_ startedOn: String?, operation: SyncClientOperation) async throws

    func saveAnswer(ownerID: UUID, questionVersionID: UUID, text: String, operation: SyncClientOperation) async throws

    func reserveDrawingUpload(revisionID: UUID, operation: SyncClientOperation) async throws -> MediaUploadReservation

    /// Uploads the payload bytes and returns the storage id for finalize.
    func uploadDrawingPayload(reservation: MediaUploadReservation, data: Data) async throws -> String

    func finalizeDrawingUpload(_ input: WidgetDrawingFinalizeInput, operation: SyncClientOperation) async throws

    func drawingDraftForRetry() async throws -> FirstDayDraft?

    func saveDrawing(
        _ payload: WidgetDrawingUploadPayload,
        mediaAssetID: UUID,
        operation: SyncClientOperation,
        condition: FirstDayDrawingPrecondition?
    ) async throws -> FirstDayDrawingReference
}

actor LiveFirstDayGateway: FirstDayGateway {
    private let client: PaeoniaConvexClient
    nonisolated var drawingEncryption: PaeoniaEncryption { client.encryption }
    /// The drawing upload, finalize and download are the widget's own calls.
    private let widget: LiveWidgetCanvasGateway
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        widget = LiveWidgetCanvasGateway(client: client)
        self.isSignedIn = isSignedIn
    }

    func startDraft() async throws -> FirstDayDraft {
        try await client.mutation("firstDay:start_first_day_draft")
    }

    func setStartedOn(_ startedOn: String?, operation: SyncClientOperation) async throws {
        // The start date is sent from the pending operations. Failing locally without a
        // session keeps it queued until the person is signed in again.
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "firstDay:set_first_day_started_on",
            args: SetFirstDayStartedOnRequest(startedOn: startedOn, operation: operation)
        )
    }

    func saveAnswer(
        ownerID: UUID, questionVersionID: UUID, text: String, operation: SyncClientOperation
    ) async throws {
        let identity = try client.encryption.requireIdentity()
        guard identity.userID == ownerID else { throw ContentProtectionError.wrongContext }
        var target: PairedFirstDayTarget?
        if let couple = identity.coupleID, identity.epochID != nil {
            target = try await client.query(
                "firstDay:get_paired_first_day_target", args: ["p_question_version_id": questionVersionID]
            )
            guard target?.coupleID == couple, try client.encryption.requireIdentity() == identity else {
                throw ContentProtectionError.wrongContext
            }
        }
        try await client.mutation(
            "firstDay:save_first_day_answer",
            args: SaveFirstDayAnswerRequest(
                questionVersionID: questionVersionID, text: text, operation: operation,
                ownerID: ownerID, target: target
            )
        )
    }

    func reserveDrawingUpload(revisionID: UUID, operation: SyncClientOperation) async throws -> MediaUploadReservation {
        try await MediaUploader(client: client).reserve(
            .widgetDrawing(revisionID: revisionID, pathContext: .firstDayDraft),
            operation: operation
        )
    }

    func uploadDrawingPayload(reservation: MediaUploadReservation, data: Data) async throws -> String {
        try await widget.uploadPayload(reservation: reservation, data: data)
    }

    func finalizeDrawingUpload(_ input: WidgetDrawingFinalizeInput, operation: SyncClientOperation) async throws {
        try await widget.finalizeDrawingUpload(input, operation: operation)
    }

    func drawingDraftForRetry() async throws -> FirstDayDraft? {
        try await client.query("firstDay:get_first_day_draft", args: ["p_drawing_only": true])
    }

    func saveDrawing(
        _ payload: WidgetDrawingUploadPayload,
        mediaAssetID: UUID,
        operation: SyncClientOperation,
        condition: FirstDayDrawingPrecondition?
    ) async throws -> FirstDayDrawingReference {
        let drawing = try await ProtectedWidgetDrawingRequest(
            payload: payload, mediaAssetID: mediaAssetID, operation: operation, encryption: client.encryption
        )
        return try await client.mutation(
            "firstDay:save_first_day_drawing", args: FirstDayDrawingRequest(drawing: drawing, condition: condition)
        )
    }
}

nonisolated private struct FirstDayDrawingRequest: Encodable {
    let drawing: ProtectedWidgetDrawingRequest
    let condition: FirstDayDrawingPrecondition?

    func encode(to encoder: any Encoder) throws {
        try drawing.encode(to: encoder)
        try condition?.encode(to: encoder)
    }
}

nonisolated enum FirstDayGatewayFactory {
    static func makeDefault() -> (any FirstDayGateway)? {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return nil
        }
        return LiveFirstDayGateway(client: client)
    }
}

// MARK: - Requests

nonisolated struct SetFirstDayStartedOnRequest: Encodable {
    let startedOn: String?
    let operation: SyncClientOperation

    enum CodingKeys: String, CodingKey {
        case startedOn = "p_started_on"
    }

    // `p_started_on` is required, so clearing the date sends an explicit null.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startedOn, forKey: .startedOn)
        try ClientOperationFields(operation).encode(to: encoder)
    }
}

nonisolated struct PairedFirstDayTarget: Decodable {
    let coupleID: UUID
    let instanceID: UUID
    let answerID: UUID?
    let previousRevision: UUID?

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case instanceID = "instance_id"
        case answerID = "answer_id"
        case previousRevision = "previous_revision"
    }
}

nonisolated struct SaveFirstDayAnswerRequest: Encodable {
    let questionVersionID: UUID
    let text: String
    let operation: SyncClientOperation
    let ownerID: UUID
    let target: PairedFirstDayTarget?

    enum CodingKeys: String, CodingKey {
        case questionVersionID = "p_question_version_id"
        case text = "p_text"
        case ownerID = "p_expected_owner_id"
        case coupleID = "p_expected_couple_id"
        case instanceID = "p_instance_id"
        case answerID = "p_answer_id"
        case previousRevision = "p_previous_revision"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(questionVersionID, forKey: .questionVersionID)
        try container.encode(text, forKey: .text)
        try container.encode(ownerID, forKey: .ownerID)
        if let target {
            try container.encode(target.coupleID, forKey: .coupleID)
            try container.encode(target.instanceID, forKey: .instanceID)
            try container.encode(target.answerID ?? operation.id, forKey: .answerID)
            try container.encodeIfPresent(target.previousRevision, forKey: .previousRevision)
        }
        try ClientOperationFields(operation).encode(to: encoder)
    }
}
