import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct InviterSetupModelTests {
    /// Someone who signed in through "I already have an account" with a new account has
    /// no first drawing waiting, so the steps before the paywall start with one. The
    /// widget step then shows the drawing just made.
    @Test func aNewAccountWithoutADrawingDrawsThenAddsTheWidgetThenAnswers() async throws {
        let defaults = try firstDayTestDefaults()
        let owner = firstDayUUID(100)
        let widgetCanvas = FirstDayCanvasFake()
        let widgetPending = WidgetPendingUploadStore(defaults: defaults)
        let welcome = WelcomeFlowModel(
            store: InMemoryWelcomeFlowStore(),
            canvas: FirstDayCanvasFake(),
            pendingUploads: WidgetPendingUploadStore(defaults: defaults, key: WelcomeDrawingStorage.pendingUploadKey),
            widgetCanvas: widgetCanvas,
            widgetPendingUploads: widgetPending,
            drawingDrafts: InMemoryWidgetDrawingDraftStore()
        )
        let firstDay = makeFirstDay(owner: owner, canvas: widgetCanvas, pending: widgetPending, defaults: defaults)

        welcome.profileCompleted(ownerUserID: owner.uuidString)
        #expect(welcome.inviterSetupIsDue(for: owner.uuidString))

        let setup = InviterSetupModel(widgetConfigurations: InviterSetupNoWidgets())
        await setup.start(ownerUserID: owner.uuidString, authorName: "Alex", firstDay: firstDay, welcomeFlow: welcome)
        #expect(setup.screen == .drawing)
        #expect(setup.stepCount == 3)

        let drawingScreen = try #require(setup.drawingViewModel)
        drawingScreen.updateDrawing(firstDayStroke())
        #expect(await drawingScreen.save())
        // Waiting where a drawing made before sign-in waits, so the invite screen sends it.
        #expect(welcome.hasWaitingDrawing)
        #expect(await widgetCanvas.loadSavedDrawing() != nil)

        await setup.finish(.drawing)
        #expect(setup.screen == .widget)
        #expect(setup.drawing != nil)

        await setup.finish(.widget)
        #expect(setup.screen == .question)
        #expect(welcome.inviterSetup?.finishedSteps == [.drawing, .widget])
    }

    private func makeFirstDay(
        owner: UUID,
        canvas: FirstDayCanvasFake,
        pending: WidgetPendingUploadStore,
        defaults: UserDefaults
    ) -> InviterFirstDayModel {
        let gateway = FirstDayGatewaySpy()
        return InviterFirstDayModel(
            ownerUserID: owner,
            authorName: "Alex",
            gateway: gateway,
            uploader: FirstDayDrawingUploadService(
                gateway: gateway,
                operationFactory: FirstDayOperationsFake(),
                pendingStore: pending,
                localStore: canvas
            ),
            canvas: canvas,
            pushAuthorization: FirstDayPushFake(),
            identityStore: WidgetSyncIdentityStore(defaults: defaults),
            questionPreferences: FirstDayPreferencesFake()
        )
    }
}

private struct InviterSetupNoWidgets: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [] }
}
