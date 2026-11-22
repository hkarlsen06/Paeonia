import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

struct PostPairingPlanTests {
    @Test func joinedPartnerGetsEveryStepInOrder() {
        let facts = PostPairingFacts(
            hasGift: true,
            startedOn: "2024-03-03",
            acceptedInvite: true,
            questionTimeIsOn: false,
            partnerAnswersWaiting: true
        )

        #expect(PostPairingPlan.steps(for: facts, finished: []) == [.gift, .date, .questionTime, .answerInvite])
    }

    @Test func inviterWhoSetEverythingUpSkipsEveryStep() {
        let facts = PostPairingFacts(startedOn: "2024-03-03", acceptedInvite: false, questionTimeIsOn: true)

        #expect(PostPairingPlan.steps(for: facts, finished: []).isEmpty)
    }

    @Test func inviterWhoseFirstDrawingIsOnTheWidgetIsAskedToAddTheWidget() {
        let inviter = PostPairingFacts(
            startedOn: "2024-03-03",
            acceptedInvite: false,
            ownDrawingNeedsWidget: true,
            questionTimeIsOn: true
        )
        var joiner = inviter
        joiner.acceptedInvite = true

        #expect(PostPairingPlan.steps(for: inviter, finished: []) == [.widget])
        #expect(PostPairingPlan.steps(for: inviter, finished: [.widget]).isEmpty)
        #expect(!PostPairingPlan.steps(for: joiner, finished: []).contains(.widget))
    }

    /// Drawing back from the gift asks for the widget there, so the plan never asks
    /// again, even when the person's own drawing is on the widget by then.
    @Test func inviterWithAGiftIsAskedForTheWidgetOnlyAfterDrawingBack() {
        let facts = PostPairingFacts(
            hasGift: true,
            startedOn: "2024-03-03",
            acceptedInvite: false,
            ownDrawingNeedsWidget: true,
            questionTimeIsOn: true
        )

        #expect(PostPairingPlan.steps(for: facts, finished: []) == [.gift])
    }

    @Test func anyoneWithoutADateIsAskedForIt() {
        let facts = PostPairingFacts(startedOn: nil, acceptedInvite: false, questionTimeIsOn: true)

        #expect(PostPairingPlan.steps(for: facts, finished: []) == [.date])
    }

    /// The location question is the last setup step, before the answer invitation
    /// that hands over to today's question.
    @Test func locationQuestionComesLastBeforeTheAnswerInvitation() {
        var facts = PostPairingFacts(
            startedOn: "2024-03-03",
            acceptedInvite: true,
            questionTimeIsOn: false,
            locationQuestionDue: true,
            partnerAnswersWaiting: true
        )

        #expect(PostPairingPlan.steps(for: facts, finished: []) == [.date, .questionTime, .location, .answerInvite])
        facts.locationQuestionDue = false
        #expect(!PostPairingPlan.steps(for: facts, finished: []).contains(.location))
    }

    @Test func questionTimeThatDidNotLoadIsSkipped() {
        let facts = PostPairingFacts(startedOn: "2024-03-03", questionTimeIsOn: nil)

        #expect(!PostPairingPlan.steps(for: facts, finished: []).contains(.questionTime))
    }

    @Test func finishedStepsNeverComeBack() {
        let facts = PostPairingFacts(
            hasGift: true,
            startedOn: "2024-03-03",
            acceptedInvite: true,
            questionTimeIsOn: false,
            partnerAnswersWaiting: true
        )

        #expect(PostPairingPlan.steps(for: facts, finished: [.gift, .date]) == [.questionTime, .answerInvite])
    }
}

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

        state.finishFirstDay(currentResolution: .paired(coupleID: coupleID))
        #expect(!state.isFirstDayPresented)
        #expect(try #require(store.postPairingProgress(forCoupleID: coupleID)).isFinished)

        var relaunched = RootPairingCelebrationState(store: store)
        relaunched.update(for: .paired(coupleID: coupleID))
        #expect(!relaunched.isFirstDayPresented)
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
        loadTimeout: Duration = .seconds(5)
    ) -> PostPairingFlowModel {
        PostPairingFlowModel(
            store: store,
            loader: loader,
            widgetConfigurations: PostPairingNoWidgets(),
            loadTimeout: loadTimeout
        )
    }

    @Test func joinedPartnerStartsWithTheGift() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))

        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        #expect(model.screen == .gift)
        #expect(model.gift != nil)
        #expect(model.acceptedInvite)
    }

    /// Who joined comes from the server, so a reinstall that lost this phone's
    /// progress still confirms the partner's date.
    @Test func joinedPartnerWithoutProgressOnThisPhoneConfirmsTheDate() async {
        let model = makeModel(store: TestPairingCelebrationStore(), loader: PostPairingFakeLoader())

        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        #expect(model.screen == .date)
    }

    @Test func anOpenedGiftIsSavedAndSkippedAfterARestart() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        model.giftOpened()
        #expect(try #require(store.postPairingProgress(forCoupleID: context.coupleID)).finishedSteps == [.gift])

        let restarted = makeModel(store: store, loader: PostPairingFakeLoader(gift: .ready(.sample)))
        restarted.prepare(context)
        await restarted.start(startedOn: "2024-03-03", acceptedInvite: true)
        #expect(restarted.screen == .date)
    }

    @Test func aGiftThatIsTooSlowIsSkipped() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample), giftDelay: .seconds(2)),
            loadTimeout: .milliseconds(50)
        )

        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        #expect(model.screen == .date)
    }

    @Test func aSlowGiftDoesNotSkipTheStepsThatLoaded() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(
                gift: .ready(.sample),
                giftDelay: .seconds(2),
                questionTimeIsOn: false,
                partnerAnswersWaiting: true
            ),
            loadTimeout: .milliseconds(200)
        )

        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        #expect(model.screen == .date)
        model.dateFinished()
        #expect(model.screen == .questionTime)
        model.questionTimeFinished()
        #expect(model.screen == .answerInvite)
    }

    @Test func inviterWithNothingLeftEndsOnHomeAtOnce() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(store: store, loader: PostPairingFakeLoader(questionTimeIsOn: true))

        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: false)

        #expect(model.screen == nil)
        #expect(model.outcome == .us)
    }

    @Test func steppingThroughEndsOnTheAnswerFlow() async throws {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = makeModel(
            store: store,
            loader: PostPairingFakeLoader(questionTimeIsOn: false, partnerAnswersWaiting: true)
        )
        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)

        #expect(model.screen == .date)
        model.dateFinished()
        #expect(model.screen == .questionTime)
        model.questionTimeFinished()
        #expect(model.screen == .answerInvite)
        model.answerInviteFinished(answerNow: true)

        #expect(model.outcome == .answerQuestions)
        let progress = try #require(store.postPairingProgress(forCoupleID: context.coupleID))
        #expect(progress.finishedSteps == [.date, .questionTime, .answerInvite])
    }

    /// The inviter finished their first answers after the partner's sequence planned its
    /// steps. The last step still leads to the answer invite.
    @Test func answersThatArriveDuringTheSequenceStillGetTheInvite() async {
        let store = TestPairingCelebrationStore()
        let loader = PostPairingFakeLoader(questionTimeIsOn: false, answersWaitingAfterFirstCheck: true)
        let model = makeModel(store: store, loader: loader)
        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: false)
        #expect(model.screen == .questionTime)

        for _ in 0 ..< 100 where await loader.answerChecks.calls < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Let the completed check publish before the person finishes the last step.
        await Task.yield()
        model.questionTimeFinished()

        #expect(model.screen == .answerInvite)
        #expect(model.outcome == nil)
    }

    @Test func finishingDoesNotWaitForTheLatePartnerAnswerRead() async {
        let gate = PostPairingAnswerGate()
        let loader = PostPairingFakeLoader(questionTimeIsOn: false, lateAnswerGate: gate)
        let model = makeModel(store: TestPairingCelebrationStore(), loader: loader)
        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: false)
        for _ in 0 ..< 100 where !(await gate.isWaiting) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.isWaiting)
        #expect(model.screen == .questionTime)

        model.questionTimeFinished()

        #expect(model.outcome == .us)
        await gate.open()
        await Task.yield()
        #expect(model.outcome == .us)
    }

    /// The next step goes in before the drawing screen closes, and the close that
    /// follows a send doesn't skip a second step.
    @Test func sendingTheDrawingMovesOnOnce() async {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = PostPairingFlowModel(
            store: store,
            loader: PostPairingFakeLoader(gift: .ready(.sample)),
            widgetConfigurations: PostPairingNoWidgets(),
            drawingViewModel: WidgetDrawingViewModel(
                service: WidgetCanvasServiceSpy(),
                uploader: WidgetCanvasUploadSpy(),
                draftStore: InMemoryWidgetDrawingDraftStore()
            )
        )
        model.prepare(context)
        await model.start(startedOn: "2024-03-03", acceptedInvite: true)
        model.giftOpened()
        model.drawBack(authorName: "Alex")

        await model.drawingSent()
        model.drawingClosed()

        #expect(model.drawingViewModel == nil)
        #expect(model.screen == .date)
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
}

private struct PostPairingFakeLoader: PostPairingDataLoading {
    var gift: PostPairingGiftLoad = .none
    var giftDelay: Duration = .zero
    var questionTimeIsOn: Bool? = true
    var partnerAnswersWaiting = false
    /// The partner's answers land after the first load.
    var answersWaitingAfterFirstCheck = false
    var lateAnswerGate: PostPairingAnswerGate?
    let answerChecks = PostPairingCallCounter()

    func partnerGift(partnerUserID _: UUID) async -> PostPairingGiftLoad {
        try? await Task.sleep(for: giftDelay)
        return gift
    }

    // swiftlint:disable async_without_await
    func ownDrawingImage(currentUserID _: UUID) async -> UIImage? {
        nil
    }

    func questionTimeIsOn() async -> Bool? {
        questionTimeIsOn
    }

    func partnerAnswersWaiting(currentUserID _: UUID) async -> Bool {
        let call = await answerChecks.next()
        if call > 1, let lateAnswerGate { await lateAnswerGate.wait() }
        return partnerAnswersWaiting || (answersWaitingAfterFirstCheck && call > 1)
    }

    // swiftlint:enable async_without_await
}

private actor PostPairingCallCounter {
    private(set) var calls = 0

    func next() -> Int {
        calls += 1
        return calls
    }
}

private struct PostPairingNoWidgets: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [] }
}

private actor PostPairingAnswerGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}
