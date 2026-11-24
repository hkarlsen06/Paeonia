import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct PostPairingCelebrationStateTests {
    private let coupleID = UUID()

    @Test func acceptedInviteStartsFirstDay() throws {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)

        state.presentAcceptedInvite()
        state.dismiss(currentResolution: .paired(coupleID: coupleID))

        #expect(!state.isPresented)
        #expect(state.isFirstDayPresented)
        let progress = try #require(store.postPairingProgress(forCoupleID: coupleID))
        #expect(!progress.isFinished)
    }

    /// The person who started the couple made their gifts before the paywall, so the
    /// celebration ends their first day and they land on Home.
    @Test func inviterHasNoFirstDaySequence() throws {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)
        state.update(for: .paired(coupleID: coupleID))
        #expect(state.isPresented)
        #expect(!state.leadsToFirstDay(.paired(coupleID: coupleID)))

        state.dismiss(currentResolution: .paired(coupleID: coupleID))

        #expect(!state.isPresented)
        #expect(!state.isFirstDayPresented)
        #expect(try #require(store.postPairingProgress(forCoupleID: coupleID)).isFinished)
        #expect(state.needsFirstDayRecorded(for: .paired(coupleID: coupleID)))
    }

    @Test func dismissedBeforeTheCoupleIsKnownStartsProgressWhenItArrives() {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)

        state.presentAcceptedInvite()
        state.dismiss(currentResolution: nil)
        #expect(state.isFirstDayPresented)

        state.update(for: .paired(coupleID: coupleID))

        #expect(state.isFirstDayPresented)
        #expect(store.hasSeenCelebration(forCoupleID: coupleID))
        #expect(store.postPairingProgress(forCoupleID: coupleID) != nil)
    }

    @Test func unfinishedFirstDayResumesOnTheNextLaunch() {
        let store = TestPairingCelebrationStore(seenCoupleIDs: [coupleID])
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: coupleID)
        var state = RootPairingCelebrationState(store: store)

        state.update(for: .paired(coupleID: coupleID))

        #expect(!state.isPresented)
        #expect(state.isFirstDayPresented)
    }

    @Test func finishedFirstDayNeverShowsAgain() throws {
        let store = TestPairingCelebrationStore(seenCoupleIDs: [coupleID])
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: coupleID)
        var state = RootPairingCelebrationState(store: store)
        state.update(for: .paired(coupleID: coupleID))

        state.endFirstDaySequence()
        state.finishFirstDay(currentResolution: .paired(coupleID: coupleID))
        #expect(!state.isFirstDayPresented)
        #expect(try #require(store.postPairingProgress(forCoupleID: coupleID)).isFinished)

        var relaunched = RootPairingCelebrationState(store: store)
        relaunched.update(for: .paired(coupleID: coupleID))
        #expect(!relaunched.isFirstDayPresented)
    }

    /// Today's question must be answered before the first day is over, so an app kill
    /// while it is open brings the sequence back, which ends on the question again. An
    /// access check meanwhile leaves the open question alone.
    @Test func firstDayIsNotFinishedWhileItsQuestionIsOpen() throws {
        let store = TestPairingCelebrationStore(seenCoupleIDs: [coupleID])
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: coupleID)
        var state = RootPairingCelebrationState(store: store)
        state.update(for: .paired(coupleID: coupleID))

        state.endFirstDaySequence()
        state.update(for: .paired(coupleID: coupleID))

        #expect(!state.isFirstDayPresented)
        #expect(try !#require(store.postPairingProgress(forCoupleID: coupleID)).isFinished)
        #expect(!state.needsFirstDayRecorded(for: .paired(coupleID: coupleID)))

        var relaunched = RootPairingCelebrationState(store: store)
        relaunched.update(for: .paired(coupleID: coupleID))
        #expect(relaunched.isFirstDayPresented)
    }

    /// Signing out clears this phone's record, so only the server remembers.
    @Test func firstDayFinishedOnTheServerShowsNothingOnAPhoneWithoutRecords() {
        var state = RootPairingCelebrationState(store: TestPairingCelebrationStore())

        state.update(for: .paired(coupleID: coupleID, firstDayFinishedAt: Date(timeIntervalSince1970: 1_900_000_000)))

        #expect(!state.isPresented)
        #expect(!state.isFirstDayPresented)
    }

    @Test func firstDayFinishedOnlyOnThisPhoneStillNeedsTheServer() {
        let store = TestPairingCelebrationStore(seenCoupleIDs: [coupleID])
        store.savePostPairingProgress(PostPairingProgress(isFinished: true), forCoupleID: coupleID)
        let state = RootPairingCelebrationState(store: store)

        #expect(state.needsFirstDayRecorded(for: .paired(coupleID: coupleID)))
        #expect(!state.needsFirstDayRecorded(
            for: .paired(coupleID: coupleID, firstDayFinishedAt: Date(timeIntervalSince1970: 1_900_000_000))
        ))
    }

    @Test func coupleCelebratedWithoutFirstDayProgressShowsNothing() {
        var state = RootPairingCelebrationState(store: TestPairingCelebrationStore(seenCoupleIDs: [coupleID]))

        state.update(for: .paired(coupleID: coupleID))

        #expect(!state.isPresented)
        #expect(!state.isFirstDayPresented)
    }
}

@MainActor
struct PostPairingFlowModelTests {
    private let context = PostPairingContext(
        currentUserID: UUID(),
        partnerUserID: UUID(),
        coupleID: UUID()
    )

    private func makeModel(
        store: TestPairingCelebrationStore,
        loader: PostPairingFakeLoader,
        loadTimeout: Duration = .seconds(5),
        drawing: WidgetDrawingViewModel? = nil
    ) -> PostPairingFlowModel {
        PostPairingFlowModel(
            store: store,
            loader: loader,
            widgetConfigurations: PostPairingNoWidgets(),
            loadTimeout: loadTimeout,
            drawingViewModel: drawing
        )
    }

    private func makeDrawingScreen() -> WidgetDrawingViewModel {
        WidgetDrawingViewModel(
            service: WidgetCanvasServiceSpy(),
            uploader: WidgetCanvasUploadSpy(),
            draftStore: InMemoryWidgetDrawingDraftStore()
        )
    }

    @Test func joinedPartnerStartsWithTheGift() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))

        model.prepare(context)
        await model.start()

        #expect(model.screen == .gift)
        #expect(model.gift != nil)
    }

    /// An app kill after the gift was opened but before a drawing went back shows the
    /// gift again, open and without its replay, so the drawing back is not skipped.
    @Test func anOpenedGiftWithoutADrawingBackResumesOpen() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        model.prepare(context)
        await model.start()

        model.giftOpened()
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).openedGift)

        let restarted = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        restarted.prepare(context)
        await restarted.start()
        #expect(restarted.screen == .gift)
        #expect(restarted.gift?.phase == .finished)
    }

    @Test func aGiftThatIsTooSlowEndsTheSequence() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample), giftDelay: .seconds(2)),
            loadTimeout: .milliseconds(50)
        )

        model.prepare(context)
        await model.start()

        #expect(model.screen == nil)
        #expect(model.isFinished)
    }

    @Test func noGiftEndsTheSequenceAtOnce() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader())

        model.prepare(context)
        await model.start()

        #expect(model.screen == nil)
        #expect(model.isFinished)
    }

    /// Unwrap, draw back, add the widget, and the sequence ends, which opens today's
    /// question. The gift never shows again after that.
    @Test func joinerSequenceEndsAfterTheWidget() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let drawingScreen = makeDrawingScreen()
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample)),
            drawing: drawingScreen
        )
        model.prepare(context)
        await model.start()
        model.giftOpened()
        model.drawBack(authorName: "Alex")
        drawingScreen.updateDrawing(firstDayStroke())
        #expect(await drawingScreen.save())

        model.drawingSent()
        await model.moveOnAfterDrawing()
        #expect(model.screen == .widgetNudge)
        #expect(!model.isFinished)
        model.widgetNudgeFinished()

        #expect(model.isFinished)
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
        let restarted = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        restarted.prepare(context)
        await restarted.start()
        #expect(restarted.screen == nil)
        #expect(restarted.isFinished)
    }

    /// Someone who drew before joining already sent their drawing. The opened gift lets
    /// them continue, which ends the sequence without the drawing screen or the widget
    /// step and counts as a drawing back, so the gift never shows again.
    @Test func continuingFromTheGiftAfterDrawingBeforeJoiningEndsTheSequence() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let loader = PostPairingFakeLoader(gift: .ready(.sampleFromSomeoneWhoDrew))
        let model = makeModel(store: store, loader: loader, drawing: makeDrawingScreen())
        model.prepare(context)
        await model.start()
        #expect(model.gift?.drewBeforeJoining == true)
        model.giftOpened()

        model.giftContinued()

        #expect(model.isFinished)
        #expect(model.drawingViewModel == nil)
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
        let restarted = makeModel(store: store, loader: loader)
        restarted.prepare(context)
        await restarted.start()
        #expect(restarted.screen == nil)
        #expect(restarted.isFinished)
    }

    /// Someone who did not draw before joining has no way past the gift but drawing back.
    @Test func continuingIsRefusedWithoutADrawingBeforeJoining() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        model.prepare(context)
        await model.start()
        model.giftOpened()

        model.giftContinued()

        #expect(!model.isFinished)
        #expect(model.screen == .gift)
        #expect(try !#require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
    }

    /// Drawing back is the only way past the gift, so closing the drawing screen without
    /// a send lands on the open gift again.
    @Test func closingTheDrawingScreenWithoutSendingStaysOnTheGift() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample)),
            drawing: makeDrawingScreen()
        )
        model.prepare(context)
        await model.start()
        model.giftOpened()
        model.drawBack(authorName: "Alex")

        model.drawingClosed()

        #expect(model.drawingViewModel == nil)
        #expect(model.screen == .gift)
        #expect(!model.isFinished)
        let progress = try #require(store.postPairingProgress(forCoupleID: context.coupleID))
        #expect(!progress.drewBack)
    }

    /// The send is kept the moment it is confirmed, so going back before the next step
    /// shows moves on as waiting on the drawing screen does, and only once.
    @Test func goingBackRightAfterSendingMovesOnOnce() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let drawingScreen = makeDrawingScreen()
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample)),
            drawing: drawingScreen
        )
        model.prepare(context)
        await model.start()
        model.giftOpened()
        model.drawBack(authorName: "Alex")
        drawingScreen.updateDrawing(firstDayStroke())
        _ = await drawingScreen.save()

        model.drawingSent()
        model.drawingClosed()
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
        await model.moveOnAfterDrawing()
        await model.moveOnAfterDrawing()

        #expect(model.drawingViewModel == nil)
        #expect(model.screen == .widgetNudge)
        #expect(model.nudgeDrawing != nil)
        #expect(!model.isFinished)
    }
}

// MARK: - Fakes

private extension AccessRouteResolution {
    static func paired(coupleID: UUID, firstDayFinishedAt: Date? = nil) -> AccessRouteResolution {
        AccessRouteResolution(
            route: .paired,
            snapshot: AccessRouteSnapshot(
                userEntitlement: nil,
                coupleEntitlement: nil,
                relationshipState: RemoteRelationshipState(
                    coupleID: coupleID,
                    relationshipStatus: .active,
                    memberStatus: .active,
                    acceptedInvite: false,
                    partnerUserID: UUID(),
                    partnerAccountName: "Robin",
                    partnerProfilePhotoAssetID: nil,
                    startedOn: "2024-03-03",
                    endedAt: nil,
                    deleteAfter: nil,
                    endedNoticeSeenAt: nil,
                    firstDayFinishedAt: firstDayFinishedAt
                ),
                hasPendingInvite: false
            )
        )
    }
}

private extension PostPairingGift {
    static let sample = PostPairingGift(drawing: PKDrawing())
    static let sampleFromSomeoneWhoDrew = PostPairingGift(drawing: PKDrawing(), drewBeforeJoining: true)
}

private struct PostPairingFakeLoader: PostPairingDataLoading {
    var gift: PostPairingGiftLoad = .none
    var giftDelay: Duration = .zero

    func partnerGift(partnerUserID _: UUID, currentUserID _: UUID) async -> PostPairingGiftLoad {
        try? await Task.sleep(for: giftDelay)
        return gift
    }
}

private struct PostPairingNoWidgets: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [] }
}
