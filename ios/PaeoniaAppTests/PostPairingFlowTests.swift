import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct PostPairingCelebrationStateTests {
    private let coupleID = UUID()

    @Test(arguments: [true, false])
    func coveringTheCelebrationBeforeTheRevealKeepsTheIntroForUnlock(continuingHeart: Bool) {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)
        let pair = AccessRouteResolution.paired(coupleID: coupleID)
        state.update(for: pair)
        let timeline = PairingCelebrationTimeline(haptics: PairingCelebrationHaptics(
            buildUp: { _ in }, burst: {}, linked: {}, settledWithoutIntro: {}
        ), continuingHeart: continuingHeart)
        timeline.begin(playsIntro: state.playsIntro, reduceMotion: false) {
            state.consumeIntro()
        }
        #expect(timeline.showsParticles)
        #expect(!timeline.partnerRevealed)
        // An encryption check can cover the first frame. It isn't a tap to skip.
        timeline.stop()
        #expect(!timeline.showsParticles)
        state.update(for: pair)
        #expect(state.playsIntro)
        #expect(!store.hasSeenCelebration(forCoupleID: coupleID))
        timeline.begin(playsIntro: state.playsIntro, reduceMotion: false) {
            state.consumeIntro()
        }
        #expect(timeline.showsHeart)
        #expect(timeline.showsParticles)
        #expect(state.playsIntro)
        timeline.skip()
        #expect(timeline.isSettled)
        #expect(!state.playsIntro)
        #expect(state.isPresented)
    }

    @Test func acceptedInviteStartsFirstDay() throws {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)

        let joined = AccessRouteResolution.paired(coupleID: coupleID, acceptedInvite: true)
        state.update(for: joined)
        state.dismiss(currentResolution: joined)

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

    @Test func aDismissalBeforeTheCoupleIsKnownCannotConsumeItsIntro() {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)

        state.dismiss(currentResolution: nil)
        #expect(!state.isFirstDayPresented)

        let joined = AccessRouteResolution.paired(coupleID: coupleID, acceptedInvite: true)
        state.update(for: joined)
        #expect(state.playsIntro)
        #expect(!store.hasSeenCelebration(forCoupleID: coupleID))
        state.dismiss(currentResolution: joined)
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

    /// On the answer path an app kill brings the question back. An access check
    /// meanwhile leaves the open question alone.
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
        widgetKinds: [String] = [],
        loadTimeout: Duration = .seconds(5), giftWait: Duration = .seconds(20),
        drawing: WidgetDrawingViewModel? = nil
    ) -> PostPairingFlowModel {
        PostPairingFlowModel(
            store: store,
            loader: loader,
            widgetConfigurations: PostPairingWidgets(kinds: widgetKinds),
            loadTimeout: loadTimeout, giftWait: giftWait,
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

    private let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }

    /// A model on the open gift with the drawing screen open, as after Draw back.
    private func makeDrawingBack(
        widgetKinds: [String] = []
    ) async -> (PostPairingFlowModel, TestPairingCelebrationStore) {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample)),
            widgetKinds: widgetKinds,
            drawing: makeDrawingScreen()
        )
        model.prepare(context)
        await model.start()
        model.giftOpened()
        model.drawBack(authorName: "Alex")
        return (model, store)
    }

    private func stage(of model: PostPairingFlowModel) -> SentDrawing.Stage? {
        guard case let .sentDrawing(sent) = model.screen else {
            return nil
        }
        return sent.stage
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
    /// gift again, open and without its replay, with the same choices available.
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

    @Test(arguments: [false, true])
    func anOpenedGiftCanWaitOrBeAnsweredInChat(openChat: Bool) async throws {
        let store = TestPairingCelebrationStore()
        let gift = PostPairingGift(drawing: PKDrawing(), revisionID: UUID())
        let loader = PostPairingFakeLoader(gift: .ready(gift))
        let model = makeModel(store: store, loader: loader)
        model.prepare(context)
        await model.start()
        model.leaveGift(openChat: openChat)
        #expect(!model.isFinished)

        model.giftOpened()
        let reopened = makeModel(store: store, loader: loader)
        reopened.prepare(context)
        await reopened.start()
        reopened.leaveGift(openChat: openChat)
        #expect(reopened.isFinished)
        #expect(reopened.destination == (openChat ? .firstDayChat : .us))
        let progress = try #require(store.postPairingProgress(forCoupleID: context.coupleID))
        #expect(!progress.drewBack)
        #expect(progress.deferredGiftRevisionID == (openChat ? nil : gift.revisionID))
    }

    @Test func aGiftThatIsTooSlowEndsTheSequence() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample), giftDelay: .seconds(2)),
            loadTimeout: .milliseconds(50),
            giftWait: .milliseconds(300)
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

    /// Unwrap, draw back, see it land, add the widget, and the sequence ends, which opens
    /// today's question. The gift never shows again after that.
    @Test func joinerSequenceEndsAfterTheWidget() async throws {
        let (model, store) = await makeDrawingBack()

        model.drawingSent(picture)
        #expect(stage(of: model) == .landed(next: .widgetNudge))
        #expect(!model.isDrawing)
        #expect(!model.isFinished)

        model.landedContinued()
        #expect(stage(of: model) == .widgetNudge)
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

    /// With the widget on the Home Screen, Continue on the landed drawing is the end.
    @Test func withTheWidgetContinuingFromTheLandedDrawingEnds() async {
        let (model, _) = await makeDrawingBack(widgetKinds: [PaeoniaAppGroup.widgetKind])

        model.drawingSent(picture)
        #expect(stage(of: model) == .landed(next: .moveOn))
        #expect(!model.isFinished)

        model.landedContinued()

        #expect(model.isFinished)
    }

    /// The landed drawing is a step of its own, and the bar knows from the start whether
    /// the widget step follows.
    @Test func progressCountsTheLandedDrawingBeforeTheNudge() async {
        let (missing, _) = await makeDrawingBack()
        #expect(missing.onboardingStage == .firstDay(finished: 0, total: 1))
        missing.drawingSent(picture)
        #expect(missing.onboardingStage == .firstDay(finished: 1, total: 3))
        missing.landedContinued()
        #expect(missing.onboardingStage == .firstDay(finished: 2, total: 3))

        let (installed, _) = await makeDrawingBack(widgetKinds: [PaeoniaAppGroup.widgetKind])
        installed.drawingSent(picture)
        #expect(installed.onboardingStage == .firstDay(finished: 1, total: 2))
    }

    @Test func aSendWithoutAPictureEndsTheSequence() async throws {
        let (model, store) = await makeDrawingBack()

        model.drawingSent(nil)

        #expect(model.isFinished)
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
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

    /// Continue is reserved for someone who already drew before joining.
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

    /// Closing the drawing screen without sending returns to the open gift.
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

        #expect(!model.isDrawing)
        #expect(model.screen == .gift)
        #expect(!model.isFinished)
        let progress = try #require(store.postPairingProgress(forCoupleID: context.coupleID))
        #expect(!progress.drewBack)
    }

    /// The send is kept the moment it is confirmed, and a second one, such as a send that
    /// reports twice, leaves the landed drawing as it is.
    @Test func aSecondSendShowsTheLandingOnce() async throws {
        let (model, store) = await makeDrawingBack()

        model.drawingSent(picture)
        let screen = model.screen
        let progress = model.onboardingStage
        model.drawingSent(picture)

        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).drewBack)
        #expect(model.screen == screen)
        #expect(model.onboardingStage == progress)
    }
}

// MARK: - Fakes

private extension AccessRouteResolution {
    static func paired(
        coupleID: UUID, acceptedInvite: Bool = false, firstDayFinishedAt: Date? = nil
    ) -> AccessRouteResolution {
        AccessRouteResolution(
            route: .paired,
            snapshot: AccessRouteSnapshot(
                userEntitlement: nil,
                coupleEntitlement: nil,
                relationshipState: RemoteRelationshipState(
                    coupleID: coupleID,
                    relationshipStatus: .active,
                    memberStatus: .active,
                    acceptedInvite: acceptedInvite,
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

private struct PostPairingWidgets: WidgetConfigurationProviding {
    let kinds: [String]

    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { kinds }
}
