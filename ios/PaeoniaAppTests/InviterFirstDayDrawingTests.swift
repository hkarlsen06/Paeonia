import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

struct FirstDayDrawingUploadServiceTests {
    @Test func aFirstDayRetryCannotDiscardANewerDescription() async throws {
        let gateway = FirstDayGatewaySpy()
        await gateway.holdNextDrawing()
        let (service, pending) = makeService(gateway: gateway, defaults: try firstDayTestDefaults())
        let first = widgetPublicationTestPayload(copying: firstDayPayload(), description: "A circle")
        let second = widgetPublicationTestPayload(copying: first, description: "The sun above our house")
        _ = try await service.markPending(first)
        let retry = Task { await service.send(first) }
        while !(await gateway.isDrawingHeld) { await Task.yield() }
        _ = try await service.markPending(second)
        let send = Task { await service.send(second) }
        await gateway.releaseDrawing()
        #expect(await retry.value == .delivered)
        #expect(await send.value == .delivered)
        #expect(await gateway.drawingDescriptions == [first.accessibilityText, second.accessibilityText])
        #expect(!pending.hasPending)
    }

    private func makeService(
        gateway: FirstDayGatewaySpy,
        canvas: FirstDayCanvasFake = FirstDayCanvasFake(),
        defaults: UserDefaults
    ) -> (FirstDayDrawingUploadService, WidgetPendingUploadStore) {
        let pendingStore = WidgetPendingUploadStore(defaults: defaults, retryDelay: 0)
        let service = FirstDayDrawingUploadService(
            gateway: gateway,
            operationFactory: FirstDayOperationsFake(),
            pendingStore: pendingStore,
            localStore: canvas
        )
        return (service, pendingStore)
    }

    @Test func aSendGoesThroughTheDraftAndClearsTheNotSentMarker() async throws {
        let defaults = try firstDayTestDefaults()
        let gateway = FirstDayGatewaySpy()
        let (service, pendingStore) = makeService(gateway: gateway, defaults: defaults)
        let payload = firstDayPayload()

        _ = try await service.markPending(payload)
        let delivery = await service.send(payload)

        #expect(delivery == .delivered)
        #expect(await gateway.steps == ["reserve", "upload", "finalize", "save"])
        #expect(!pendingStore.hasPending)
    }

    @Test func aFailedSendKeepsTheDrawingWaiting() async throws {
        let defaults = try firstDayTestDefaults()
        let gateway = FirstDayGatewaySpy()
        await gateway.fail("save")
        let (service, pendingStore) = makeService(gateway: gateway, defaults: defaults)
        let payload = firstDayPayload()

        _ = try await service.markPending(payload)
        let delivery = await service.send(payload)

        #expect(delivery == .waiting)
        #expect(pendingStore.hasPending)
        // An ended relationship's purge keeps a first day drawing that has not gone out.
        #expect(pendingStore.pendingSnapshot?.isFirstDay == true)
        #expect(await service.hasPendingUpload)
    }

    @Test func aRetrySendsTheFirstDrawingSavedOnThisPhone() async throws {
        let defaults = try firstDayTestDefaults()
        let payload = firstDayPayload()
        let gateway = FirstDayGatewaySpy()
        await gateway.fail("upload")
        let (service, pendingStore) = makeService(
            gateway: gateway,
            canvas: FirstDayCanvasFake(drawingData: payload.drawingData),
            defaults: defaults
        )
        _ = try await service.markPending(payload)
        #expect(await service.send(payload) == .waiting)

        await gateway.fail("none")
        let isSent = await service.retryPending()

        #expect(isSent)
        #expect(!pendingStore.hasPending)
        #expect(await gateway.steps.suffix(4) == ["reserve", "upload", "finalize", "save"])
    }

    @Test func anUnavailableFirstDrawingStopsOnlyAutomaticReplacement() async throws {
        let payload = firstDayPayload()
        let draft = try JSONDecoder().decode(
            FirstDayDraft.self, from: Data(#"{"drawing":null,"drawing_unreadable":true}"#.utf8)
        )
        let gateway = FirstDayGatewaySpy(draft: draft)
        let (service, pending) = makeService(
            gateway: gateway, canvas: FirstDayCanvasFake(drawingData: payload.drawingData),
            defaults: try firstDayTestDefaults()
        )
        _ = try await service.markPending(payload)
        #expect(await !service.retryPending())
        #expect(pending.pendingSnapshot?.publicationID == payload.publicationID)
        #expect(await gateway.steps == ["readDrawing"])
        #expect(await gateway.acceptedDrawings.isEmpty)

        let explicitEdit = firstDayPayload("I chose a different drawing")
        _ = try await service.markPending(explicitEdit)
        #expect(await service.send(explicitEdit) == .delivered)
        #expect(!pending.hasPending)
        #expect(await gateway.acceptedDrawings.count == 1)
    }

    @Test func aDrawingChangedWhileTheRetryWasInFlightKeepsBothCopies() async throws {
        let payload = firstDayPayload()
        let gateway = FirstDayGatewaySpy()
        let defaults = try firstDayTestDefaults()
        let (service, pending) = makeService(
            gateway: gateway, canvas: FirstDayCanvasFake(drawingData: payload.drawingData), defaults: defaults
        )
        _ = try await service.markPending(payload)
        await gateway.holdNextDrawing()
        let retry = Task { await service.retryPending() }
        while !(await gateway.isDrawingHeld) { await Task.yield() }
        let remote = FirstDayDrawingReference(mediaAssetID: UUID(), revisionID: UUID())
        await gateway.replaceDraft(FirstDayDraft(startedOn: nil, question: nil, drawing: remote))
        await gateway.releaseDrawing()
        #expect(await !retry.value)
        #expect(await gateway.draft.drawing == remote)
        #expect(await gateway.acceptedDrawings.isEmpty)
        #expect(pending.pendingSnapshot?.publicationID == payload.publicationID)

        let (relaunched, restored) = makeService(
            gateway: gateway, canvas: FirstDayCanvasFake(drawingData: payload.drawingData), defaults: defaults
        )
        let condition = try #require(restored.pendingSnapshot?.progress?.firstDayCondition)
        #expect(condition.revisionID == nil)
        #expect(await !relaunched.retryPending())
        #expect(await gateway.acceptedDrawings.isEmpty)
        #expect(await gateway.steps.last == "readDrawing")
        #expect(restored.pendingSnapshot?.publicationID == payload.publicationID)
        let replacement = firstDayPayload("Replace the old drawing")
        _ = try await relaunched.markPending(replacement)
        #expect(await relaunched.send(replacement) == .delivered)
        #expect(!restored.hasPending)
    }

    @Test func anOlderProgressRecordAdoptsItsFirstVerifiedDraftOnlyOnce() async throws {
        let payload = firstDayPayload()
        let remote = FirstDayDrawingReference(mediaAssetID: UUID(), revisionID: UUID())
        let gateway = FirstDayGatewaySpy(draft: FirstDayDraft(startedOn: nil, question: nil, drawing: remote))
        let (service, pending) = makeService(
            gateway: gateway, canvas: FirstDayCanvasFake(drawingData: payload.drawingData),
            defaults: try firstDayTestDefaults()
        )
        _ = try await service.markPending(payload)
        var progress = WidgetUploadProgress(
            revisionID: UUID(), reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2), personal: true
        )
        progress.submitOperation = .init(clientID: UUID(), clientSequence: 3)
        let bytes = try JSONEncoder().encode(progress)
        #expect(!bytes.contains(Data("firstDayCondition".utf8)))
        let old = try JSONDecoder().decode(WidgetUploadProgress.self, from: bytes)
        try pending.persistProgress(old, publicationID: payload.publicationID)
        await gateway.fail("upload")
        #expect(await !service.retryPending())
        #expect(pending.pendingSnapshot?.progress?.firstDayCondition?.revisionID == remote.revisionID)
        await gateway.fail("none")
        #expect(await service.retryPending())
        #expect(!pending.hasPending)
    }

    @Test func anUnavailableDraftReadCannotBeMistakenForAnEmptyDraft() async throws {
        let payload = firstDayPayload()
        let gateway = FirstDayGatewaySpy()
        let (service, pending) = makeService(
            gateway: gateway, canvas: FirstDayCanvasFake(drawingData: payload.drawingData),
            defaults: try firstDayTestDefaults()
        )
        _ = try await service.markPending(payload)
        await gateway.fail("readDrawing")
        #expect(await !service.retryPending())
        #expect(await gateway.steps == ["readDrawing"])
        #expect(pending.hasPending)
        await gateway.fail("none")
        #expect(await service.retryPending())
        #expect(!pending.hasPending)
    }

    @Test func aRetryLeavesAPairedDrawingToTheCouplesUploader() async throws {
        let defaults = try firstDayTestDefaults()
        let payload = firstDayPayload()
        let gateway = FirstDayGatewaySpy()
        let (service, pendingStore) = makeService(
            gateway: gateway,
            canvas: FirstDayCanvasFake(drawingData: payload.drawingData),
            defaults: defaults
        )
        try pendingStore.markPending(
            payload, contentHash: FirstDayDrawingUploadService.sha256Hex(of: payload.drawingData)
        )

        let isSent = await service.retryPending()

        #expect(!isSent)
        #expect(pendingStore.hasPending)
        #expect(await gateway.steps.isEmpty)
    }
}

@MainActor
struct InviterFirstDayModelTests {
    private func makeModel(
        gateway: FirstDayGatewaySpy,
        canvas: FirstDayCanvasFake = FirstDayCanvasFake(),
        push: FirstDayPushFake = FirstDayPushFake(),
        defaults: UserDefaults,
        identityStore: WidgetSyncIdentityStore? = nil
    ) -> InviterFirstDayModel {
        InviterFirstDayModel(
            ownerUserID: firstDayUUID(100),
            authorName: "Alex",
            gateway: gateway,
            uploader: FirstDayDrawingUploadService(
                gateway: gateway,
                operationFactory: FirstDayOperationsFake(),
                pendingStore: WidgetPendingUploadStore(defaults: defaults),
                localStore: canvas
            ),
            canvas: canvas,
            pushAuthorization: push,
            identityStore: identityStore ?? WidgetSyncIdentityStore(defaults: defaults),
            questionPreferences: FirstDayPreferencesFake()
        )
    }

    @Test func setupKeepsTheQuestionFailureUntilARetryLoadsThePrompt() async throws {
        let gateway = FirstDayGatewaySpy()
        let model = makeModel(gateway: gateway, defaults: try firstDayTestDefaults())
        await gateway.fail("start")
        await model.loadQuestion()
        #expect(model.hasLoaded)
        #expect(model.loadFailure == .offline)
        await model.loadQuestion()
        #expect(model.loadFailure == .offline)
        #expect(model.draft == nil)

        await gateway.fail("none")
        await model.loadQuestion()
        #expect(model.loadFailure == nil)
        #expect(model.draft?.question != nil)
    }

    /// The widget sync in the signed-in app reads the same store the model writes, so it
    /// names the first drawing. The name stays in that process and never reaches the
    /// App Group defaults an extension or a later launch can read.
    @Test func loadSavesTheNameTheWidgetShowsForTheFirstDrawing() async throws {
        let defaults = try firstDayTestDefaults()
        let store = WidgetSyncIdentityStore(defaults: defaults)
        let model = makeModel(gateway: FirstDayGatewaySpy(), defaults: defaults, identityStore: store)

        await model.load()

        let identity = store.load()
        #expect(identity.currentUserID == firstDayUUID(100))
        #expect(identity.currentDisplayName == "Alex")
        #expect(identity.partnerDisplayName == nil)
        #expect(WidgetCanvasSyncService.authorName(for: firstDayUUID(100), identity: identity) == "Alex")

        let relaunched = WidgetSyncIdentityStore(defaults: defaults).load()
        #expect(relaunched.currentUserID == firstDayUUID(100))
        #expect(relaunched.currentDisplayName == nil)
        let stored = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        #expect(!stored.contains { $0.contains("Alex") })
    }

    /// The drawing made on the welcome flow's drawing screen before there is an account
    /// moves to the widget's canvas at sign-in, and is sent to the first day draft when
    /// the invite screen loads.
    @Test func aDrawingMadeBeforeSignInGoesToTheDraftWhenTheInviteScreenLoads() async throws {
        let defaults = try firstDayTestDefaults()
        let canvas = FirstDayCanvasFake()
        let pendingStore = WidgetPendingUploadStore(defaults: defaults)
        let welcome = WelcomeFlowModel(
            store: InMemoryWelcomeFlowStore(),
            canvas: FirstDayCanvasFake(),
            pendingUploads: WidgetPendingUploadStore(defaults: defaults, key: WelcomeDrawingStorage.pendingUploadKey),
            widgetCanvas: canvas,
            widgetPendingUploads: pendingStore,
            drawingDrafts: InMemoryWidgetDrawingDraftStore()
        )
        let drawingViewModel = welcome.drawingViewModel()
        drawingViewModel.updateDrawing(firstDayStroke())
        await drawingViewModel.save()
        welcome.finishDrawing()

        #expect(drawingViewModel.delivery == .sent)
        #expect(welcome.step == .signIn(.start))
        #expect(await canvas.loadSavedDrawing() == nil)

        await welcome.sessionStarted(ownerUserID: firstDayUUID(100).uuidString)

        #expect(welcome.hasWaitingDrawing)
        #expect(await canvas.loadSavedDrawing() != nil)

        let gateway = FirstDayGatewaySpy()
        await makeModel(gateway: gateway, canvas: canvas, defaults: defaults).load()

        // The draft is read again after the save, so the share text can name the drawing.
        #expect(await gateway.steps.suffix(5) == ["reserve", "upload", "finalize", "save", "start"])
        #expect(!pendingStore.hasPending)
    }
}

struct FirstDayPurgeTests {
    private let drawing = Data("first drawing".utf8)

    private func pending(isFirstDay: Bool) throws -> WidgetPendingUploadSnapshot? {
        let store = WidgetPendingUploadStore(defaults: try firstDayTestDefaults())
        try store.markPending(
            firstDayPayload("first drawing"),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: drawing),
            isFirstDay: isFirstDay
        )
        return store.pendingSnapshot
    }

    @Test func anEndedRelationshipKeepsAnUnsentFirstDayDrawingButNotACouplesDrawing() throws {
        let ended = LocalPrivacyPurgeScope.relationshipContentPurged(clearAccessSnapshot: false)

        #expect(LiveLocalPrivateContentPurger.keepsUnsentFirstDayDrawing(
            scope: ended,
            pending: try pending(isFirstDay: true),
            savedDrawing: drawing
        ))
        #expect(!LiveLocalPrivateContentPurger.keepsUnsentFirstDayDrawing(
            scope: ended,
            pending: try pending(isFirstDay: false),
            savedDrawing: drawing
        ))
    }

    @Test func signOutAndAMismatchedDrawingClearTheFirstDayDrawing() throws {
        let firstDay = try pending(isFirstDay: true)

        #expect(!LiveLocalPrivateContentPurger.keepsUnsentFirstDayDrawing(
            scope: .departingUser,
            pending: firstDay,
            savedDrawing: drawing
        ))
        #expect(!LiveLocalPrivateContentPurger.keepsUnsentFirstDayDrawing(
            scope: .relationshipContentPurged(clearAccessSnapshot: true),
            pending: firstDay,
            savedDrawing: Data("another drawing".utf8)
        ))
    }
}
