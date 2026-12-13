import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct InviterSetupModelTests {
    private let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }

    /// Someone who signed in through "I already have an account" with a new account has
    /// no first drawing waiting, so the steps before the paywall start with one. Its
    /// landing and the widget how-to are one screen on the picture just sent.
    @Test func aNewAccountWithoutADrawingDrawsThenAddsTheWidgetThenAnswers() async throws {
        let defaults = try firstDayTestDefaults()
        let owner = firstDayUUID(100)
        let widgetCanvas = FirstDayCanvasFake()
        let welcome = makeWelcome(defaults: defaults, widgetCanvas: widgetCanvas)
        let firstDay = makeFirstDay(owner: owner, canvas: widgetCanvas, defaults: defaults)

        welcome.profileCompleted(ownerUserID: owner.uuidString)
        #expect(welcome.inviterSetupIsDue(for: owner.uuidString))

        let setup = InviterSetupModel(widgetConfigurations: InviterSetupNoWidgets())
        await setup.start(ownerUserID: owner.uuidString, authorName: "Alex", firstDay: firstDay, welcomeFlow: welcome)
        #expect(setup.screen == .drawing)

        let drawingScreen = try #require(setup.drawingViewModel)
        drawingScreen.updateDrawing(firstDayStroke())
        #expect(await drawingScreen.save())
        // Waiting where a drawing made before sign-in waits, so the invite screen sends it.
        #expect(welcome.hasWaitingDrawing)
        #expect(await widgetCanvas.loadSavedDrawing() != nil)

        await setup.drawingSent(picture)
        #expect(welcome.inviterSetup?.finishedSteps == [.drawing])
        #expect(stage(of: setup) == .landed(next: .widgetNudge))

        await setup.landedContinued()
        #expect(stage(of: setup) == .widgetNudge)
        #expect(welcome.inviterSetup?.finishedSteps == [.drawing])

        await setup.widgetNudgeFinished()
        #expect(setup.screen == .question)
        #expect(welcome.inviterSetup?.finishedSteps == [.drawing, .widget])
    }

    @Test func anAppKillAfterTheSendDoesNotAskToDrawAgain() async throws {
        let defaults = try firstDayTestDefaults()
        let owner = firstDayUUID(101)
        let store = InMemoryWelcomeFlowStore()
        let first = try await startedSetup(owner: owner, store: store, defaults: defaults)
        await first.setup.drawingSent(picture)

        let resumed = try await startedSetup(owner: owner, store: store, defaults: defaults, loadDrawing: picture)
        #expect(stage(of: resumed.setup) == .widgetNudge)
        #expect(resumed.setup.drawingViewModel == nil)
    }

    @Test func withTheWidgetContinuingFromTheLandedDrawingGoesToTheQuestion() async throws {
        let started = try await startedSetup(owner: firstDayUUID(102), widgetInstalled: true)
        await started.setup.drawingSent(picture)
        #expect(stage(of: started.setup) == .landed(next: .moveOn))

        await started.setup.landedContinued()
        #expect(started.setup.screen == .question)
        #expect(started.welcome.inviterSetup?.finishedSteps == [.drawing])
    }

    @Test func progressCountsTheLandedDrawingBeforeTheNudge() async throws {
        let missing = try await startedSetup(owner: firstDayUUID(103))
        #expect(progress(of: missing.setup) == [0, 4])
        await missing.setup.drawingSent(picture)
        #expect(progress(of: missing.setup) == [1, 4])
        await missing.setup.landedContinued()
        #expect(progress(of: missing.setup) == [2, 4])
        await missing.setup.widgetNudgeFinished()
        #expect(progress(of: missing.setup) == [3, 4])

        let installed = try await startedSetup(owner: firstDayUUID(104), widgetInstalled: true)
        #expect(progress(of: installed.setup) == [0, 3])
        await installed.setup.drawingSent(picture)
        #expect(progress(of: installed.setup) == [1, 3])
        await installed.setup.landedContinued()
        #expect(progress(of: installed.setup) == [2, 3])
    }

    @Test func aSecondSendShowsTheLandingOnce() async throws {
        let started = try await startedSetup(owner: firstDayUUID(105))
        await started.setup.drawingSent(picture)
        await started.setup.drawingSent(picture)
        #expect(stage(of: started.setup) == .landed(next: .widgetNudge))
        #expect(progress(of: started.setup) == [1, 4])
    }

    @Test func aSendWithoutAPictureMovesOn() async throws {
        let started = try await startedSetup(owner: firstDayUUID(106), widgetInstalled: true)
        await started.setup.drawingSent(nil)
        #expect(started.setup.screen == .question)
        #expect(started.welcome.inviterSetup?.finishedSteps == [.drawing])
    }

    @Test func deferringTheQuestionFinishesSetupWithoutInventingAnAnswer() async throws {
        let owner = firstDayUUID(108)
        let started = try await startedSetup(owner: owner, widgetInstalled: true)
        await started.setup.drawingSent(nil)
        #expect(started.setup.screen == .question)
        await started.setup.questionStepFinished()
        #expect(!started.welcome.inviterSetupIsDue(for: owner.uuidString))
        #expect(started.setup.firstDay?.hasAnsweredQuestion == false)
    }

    @Test func aResumeWithoutTheSavedDrawingSkipsTheWidget() async throws {
        let owner = firstDayUUID(107)
        let store = InMemoryWelcomeFlowStore()
        let first = try await startedSetup(owner: owner, store: store)
        await first.setup.drawingSent(picture)

        let resumed = try await startedSetup(owner: owner, store: store, loadDrawing: nil)
        #expect(resumed.setup.screen == .question)
    }

    private struct Started {
        let setup: InviterSetupModel
        let welcome: WelcomeFlowModel
    }

    /// A setup started at the first step it has to show. `loadDrawing` is what the widget
    /// step finds saved, and nil for no drawing at all.
    private func startedSetup(
        owner: UUID,
        store: InMemoryWelcomeFlowStore = InMemoryWelcomeFlowStore(),
        defaults: UserDefaults? = nil,
        widgetInstalled: Bool = false,
        loadDrawing: UIImage? = nil
    ) async throws -> Started {
        let defaults = try defaults ?? firstDayTestDefaults()
        let widgetCanvas = FirstDayCanvasFake()
        let welcome = makeWelcome(store: store, defaults: defaults, widgetCanvas: widgetCanvas)
        let firstDay = makeFirstDay(owner: owner, canvas: widgetCanvas, defaults: defaults)
        welcome.profileCompleted(ownerUserID: owner.uuidString)
        let setup = InviterSetupModel(
            widgetConfigurations: widgetInstalled ? InviterSetupInstalledWidget() : InviterSetupNoWidgets(),
            loadDrawing: { loadDrawing }
        )
        await setup.start(ownerUserID: owner.uuidString, authorName: "Alex", firstDay: firstDay, welcomeFlow: welcome)
        return Started(setup: setup, welcome: welcome)
    }

    private func stage(of setup: InviterSetupModel) -> SentDrawing.Stage? {
        guard case let .sentDrawing(sent) = setup.screen else {
            return nil
        }
        return sent.stage
    }

    /// The finished and total steps the progress bar shows.
    private func progress(of setup: InviterSetupModel) -> [Int] {
        guard case let .inviterSetup(finished, total) = setup.onboardingStage else {
            return []
        }
        return [finished, total]
    }

    private func makeWelcome(
        store: InMemoryWelcomeFlowStore = InMemoryWelcomeFlowStore(),
        defaults: UserDefaults,
        widgetCanvas: FirstDayCanvasFake
    ) -> WelcomeFlowModel {
        WelcomeFlowModel(
            store: store,
            canvas: FirstDayCanvasFake(),
            pendingUploads: WidgetPendingUploadStore(defaults: defaults, key: WelcomeDrawingStorage.pendingUploadKey),
            widgetCanvas: widgetCanvas,
            widgetPendingUploads: WidgetPendingUploadStore(defaults: defaults),
            drawingDrafts: InMemoryWidgetDrawingDraftStore()
        )
    }

    private func makeFirstDay(
        owner: UUID,
        canvas: FirstDayCanvasFake,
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
                pendingStore: WidgetPendingUploadStore(defaults: defaults),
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

private struct InviterSetupInstalledWidget: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [PaeoniaAppGroup.widgetKind] }
}
