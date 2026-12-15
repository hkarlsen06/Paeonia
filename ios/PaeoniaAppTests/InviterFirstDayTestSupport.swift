import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

/// Records the first day calls and fails the ones a test asks it to.
actor FirstDayGatewaySpy {
    var draft: FirstDayDraft
    private(set) var steps: [String] = []
    private(set) var savedAnswers: [(questionVersionID: UUID, text: String)] = []
    private var failingStep: String?
    private var failure: any Error = URLError(.notConnectedToInternet)
    private var holdsNextDrawing = false
    private var drawingRelease: CheckedContinuation<Void, Never>?
    private(set) var isDrawingHeld = false
    private(set) var drawingDescriptions: [String?] = []
    private var revisionsByAsset: [UUID: UUID] = [:]
    var acceptedDrawingOverride: FirstDayDrawingReference?
    private(set) var acceptedDrawings: [FirstDayDrawingReference] = []

    func holdNextDrawing() { holdsNextDrawing = true }
    func releaseDrawing() { drawingRelease?.resume(); drawingRelease = nil }
    func returnDrawing(_ reference: FirstDayDrawingReference) { acceptedDrawingOverride = reference }
    func replaceDraft(_ replacement: FirstDayDraft) { draft = replacement }

    init(draft: FirstDayDraft = firstDayDraft()) {
        self.draft = draft
    }

    func fail(_ step: String, with error: any Error = URLError(.notConnectedToInternet)) {
        failingStep = step
        failure = error
    }

    private func record(_ step: String) throws {
        steps.append(step)
        if step == failingStep {
            throw failure
        }
    }

    func startDraft() throws -> FirstDayDraft {
        try record("start")
        return draft
    }

    func setStartedOn(_ startedOn: String?, operation _: SyncClientOperation) throws {
        try record("startedOn")
    }

    func saveAnswer(ownerID _: UUID, questionVersionID: UUID, text: String, operation _: SyncClientOperation) throws {
        try record("answer")
        savedAnswers.append((questionVersionID, text))
    }

    func reserveDrawingUpload(revisionID: UUID, operation _: SyncClientOperation) throws -> MediaUploadReservation {
        try record("reserve")
        let mediaAssetID = UUID()
        revisionsByAsset[mediaAssetID] = revisionID
        return MediaUploadReservation(
            mediaAssetID: mediaAssetID,
            bucket: "widget-drawings",
            storagePath: "drafts/test",
            uploadURL: URL(fileURLWithPath: "/")
        )
    }

    func uploadDrawingPayload(reservation _: MediaUploadReservation, data _: Data) throws -> String {
        try record("upload")
        return "storage"
    }

    func finalizeDrawingUpload(_: WidgetDrawingFinalizeInput, operation _: SyncClientOperation) throws {
        try record("finalize")
    }

    func drawingDraftForRetry() throws -> FirstDayDraft? {
        try record("readDrawing")
        return draft
    }

    func saveDrawing(
        _ payload: WidgetDrawingUploadPayload, mediaAssetID: UUID, operation _: SyncClientOperation,
        condition: FirstDayDrawingPrecondition?
    ) async throws -> FirstDayDrawingReference {
        try record("save")
        drawingDescriptions.append(payload.accessibilityText)
        if holdsNextDrawing {
            holdsNextDrawing = false
            await withCheckedContinuation { drawingRelease = $0; isDrawingHeld = true }
        }
        if let condition, try condition != FirstDayDrawingPrecondition(draft) {
            throw ContentProtectionError.staleRevision
        }
        let accepted: FirstDayDrawingReference
        if let acceptedDrawingOverride {
            accepted = acceptedDrawingOverride
        } else {
            guard let revisionID = revisionsByAsset[mediaAssetID] else { throw WidgetCanvasGatewayError.emptyResponse }
            accepted = FirstDayDrawingReference(mediaAssetID: mediaAssetID, revisionID: revisionID)
        }
        acceptedDrawings.append(accepted)
        draft = FirstDayDraft(startedOn: draft.startedOn, question: draft.question, drawing: accepted)
        return accepted
    }
}

extension FirstDayGatewaySpy: FirstDayGateway {}

/// The widget's saved drawing, in memory.
actor FirstDayCanvasFake {
    func capturePublicationTicket(for payload: WidgetDrawingUploadPayload) -> WidgetCanvasPublicationTicket {
        widgetPublicationTestTicket(for: payload)
    }
    func acceptPublication(_: WidgetCanvasPublicationTicket, revisionID _: UUID) {}

    private(set) var drawingData: Data?

    init(drawingData: Data? = nil) {
        self.drawingData = drawingData
    }

    func loadSavedDrawing() -> Data? {
        drawingData
    }

    func saveDrawing(_ drawingData: Data, canvasSize _: CGSize, authorName _: String?, createdAt _: Date) {
        self.drawingData = drawingData
    }

    func saveDescribedDrawing(
        _ data: Data, canvasSize: CGSize, authorName: String?, createdAt: Date,
        revisionID _: UUID?, accessibilityText _: String?, publicationID _: UUID?
    ) {
        saveDrawing(data, canvasSize: canvasSize, authorName: authorName, createdAt: createdAt)
    }

    func clearForPrivacy() {
        drawingData = nil
    }
}

extension FirstDayCanvasFake: WidgetCanvasManaging {}

/// Records the couple date write a queued first day date turns into.
actor FirstDayRelationshipDatesSpy {
    private(set) var savedStartedOn: PairingStartDate?
    private(set) var savedOwnerUserID: UUID?
    private(set) var savedOperation: SyncClientOperation?
    /// A date the couple already had before the queued one was handled.
    private var existingStartedOn: String?

    func seedExisting(_ startedOn: String) {
        existingStartedOn = startedOn
    }

    func loadStartedOn(ownerUserID _: UUID) -> RelationshipStartedOnLocalState {
        RelationshipStartedOnLocalState(
            startedOn: savedStartedOn?.rawValue ?? existingStartedOn,
            hasPendingChange: savedStartedOn != nil
        )
    }

    func setStartedOn(_ startedOn: PairingStartDate, ownerUserID: UUID, operation: SyncClientOperation) {
        savedStartedOn = startedOn
        savedOwnerUserID = ownerUserID
        savedOperation = operation
    }
}

extension FirstDayRelationshipDatesSpy: RelationshipStartedOnDataServicing {}

// swiftlint:disable async_without_await
nonisolated struct FirstDayPushFake: PushAuthorizationProviding {
    var isUndecided = false
    var denied = false

    func isNotDetermined() async -> Bool { isUndecided }
    func requestAuthorizationIfNeeded() async -> Bool { true }
    func isDenied() async -> Bool { denied }
}

nonisolated struct FirstDayPreferencesFake: NotificationPreferencesProviding {
    var questionTimeEnabled = false

    func loadNotificationPreferences() async throws -> NotificationPreferences {
        var preferences = NotificationPreferences()
        preferences.questionTime.isEnabled = questionTimeEnabled
        return preferences
    }

    func setNotificationPreference(_: NotificationPreferenceKind, enabled _: Bool) async throws {}

    func setQuestionTimeReminder(_: QuestionTimeReminder) async throws {}
}

nonisolated struct FirstDayOperationsFake: WidgetCanvasClientOperationProviding {
    func makeOperation() async -> SyncClientOperation {
        SyncClientOperation(clientID: firstDayUUID(9), clientSequence: 1)
    }
}

// swiftlint:enable async_without_await

nonisolated func firstDayUUID(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number)) ?? UUID()
}

/// The draft's question, not answered yet.
nonisolated func firstDayQuestion() -> FirstDayQuestion {
    FirstDayQuestion(questionVersionID: firstDayUUID(1), promptEN: "Prompt", promptNB: "Spørsmål")
}

/// A draft with its question not answered yet.
nonisolated func firstDayDraft() -> FirstDayDraft {
    FirstDayDraft(startedOn: nil, question: firstDayQuestion(), drawing: nil)
}

func firstDayTestDefaults() throws -> UserDefaults {
    let suite = "InviterFirstDayTests.\(UUID().uuidString)"
    return try #require(UserDefaults(suiteName: suite))
}

func firstDayPayload(_ text: String = "drawing") -> WidgetDrawingUploadPayload {
    WidgetDrawingUploadPayload(
        drawingData: Data(text.utf8),
        canvasSide: 320,
        strokeCount: 1,
        pointCount: 2,
        bounds: CGRect(x: 10, y: 20, width: 30, height: 40)
    )
}

func firstDayStroke() -> PKDrawing {
    let points = [CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 80)].enumerated().map { index, location in
        PKStrokePoint(
            location: location,
            timeOffset: TimeInterval(index) * 0.01,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
    }
    let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSinceReferenceDate: 800_000_000))
    return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
}
