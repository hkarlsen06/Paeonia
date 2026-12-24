import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct FirstFlowerTests {
    private let coupleID = UUID()

    /// The couple's flower opens once for each of the two, whoever made the code.
    @Test(arguments: [true, false]) func bothPartnersWaitForTheFirstFlowerOnce(joined: Bool) {
        let store = TestPairingCelebrationStore()
        var state = RootPairingCelebrationState(store: store)
        let resolution = AccessRouteResolution.paired(coupleID: coupleID, acceptedInvite: joined)
        state.update(for: resolution)
        #expect(!store.awaitsFirstFlower(forCoupleID: coupleID))

        state.dismiss(currentResolution: resolution)
        #expect(store.awaitsFirstFlower(forCoupleID: coupleID))

        store.markFirstFlowerSeen(forCoupleID: coupleID)
        state.endFirstDaySequence()
        state.finishFirstDay(currentResolution: resolution)
        #expect(!store.awaitsFirstFlower(forCoupleID: coupleID))
    }

    /// A couple that paired before the app had the flower is long past its first answer.
    @Test func progressFromAnOlderAppDoesNotWaitForTheFlower() throws {
        let saved = Data(#"{"openedGift":true,"drewBack":true,"isFinished":true}"#.utf8)
        #expect(try JSONDecoder().decode(PostPairingProgress.self, from: saved).awaitsFirstFlower != true)
    }

    // MARK: - After an answer

    /// The partner has answered today's question. The user answered only a topic question that the
    /// partner hasn't, so the two have no question in common yet.
    @Test func answeringOnlyATopicQuestionBringsNoFlower() async throws {
        let model = await makeModel(rows: [row(partnerAnswered: true)])
        model.setTopicQuestions(try [#require(question(row(answered: true)))], topicKey: "travel")

        #expect(model.homeCardState.hasPartnerAnsweredToday)
        #expect(model.firstFlower == .notYet)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .asks)
    }

    /// The user answered first and hasn't read the partner's answer, and then closes another question.
    @Test func anUnreadAnswerKeepsTheFlowerWaitingAndHoldsTheAsks() async {
        let shared = row(answered: true, partnerAnswered: true, canRead: true)
        let model = await makeModel(rows: [shared])

        #expect(model.homeCardState.hasPartnerAnsweredToday)
        #expect(model.firstFlower == .onItsWay)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .firstFlower)

        model.seenPartnerAnswerIDs = [shared.instanceID]
        #expect(model.firstFlower == .due)
    }

    /// The partner answered yesterday's question and not today's. The flower comes before the
    /// question about the daily reminder.
    @Test func yesterdaysSharedAnswerBringsTheFlowerBeforeTheReminder() async {
        let yesterday = row(answered: true, partnerAnswered: true, canRead: true, isToday: false)
        let model = await makeModel(rows: [row(), yesterday])
        model.seenPartnerAnswerIDs = [yesterday.instanceID]

        #expect(!model.homeCardState.hasPartnerAnsweredToday)
        #expect(model.firstFlower == .due)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .firstFlower)
    }

    /// Both had answered before midnight and the user reads the partner's answer the next morning, when
    /// the server no longer sends that question.
    @Test func anAnswerReadTheNextDayBringsTheFlower() async {
        let model = await makeModel(rows: [])
        #expect(model.firstFlower == .notYet)

        model.seenPartnerAnswerIDs = [UUID()]
        #expect(model.firstFlower == .due)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .firstFlower)
        #expect(model.afterSharing(awaitsFirstFlower: false) == .asks)
    }

    /// An unread answer to a topic question can wait for weeks, so it holds back no asks. The flower
    /// still opens once it is read.
    @Test func anUnreadTopicAnswerLetsTheAsksThrough() async throws {
        let shared = row(answered: true, partnerAnswered: true, canRead: true)
        let model = await makeModel(rows: [])
        model.setTopicQuestions(try [#require(question(shared))], topicKey: "travel")

        #expect(model.firstFlower == .notYet)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .asks)

        model.seenPartnerAnswerIDs = [shared.instanceID]
        #expect(model.firstFlower == .due)
    }

    /// An answer read in an earlier couple opens no flower in the next one, whichever way the phone
    /// got from the one to the other.
    @Test(arguments: [true, false]) func aNewCoupleStartsWithNoAnswerRead(joined: Bool) async {
        let user = TestDailyChallengeIDs.currentUser
        let chat = ChatTestFixture()
        let cache = InMemoryThreadChatCache()
        _ = await cache.markPartnerAnswerSeen(ownerUserID: user, instanceID: UUID())
        let model = await makeModel(rows: [], chatService: ThreadChatService(
            gateway: chat.gateway, cache: cache, pendingOperationStore: chat.pendingStore))
        #expect(model.firstFlower == .due)

        let resolution = AccessRouteResolution.paired(coupleID: coupleID, acceptedInvite: joined)
        let store = TestPairingCelebrationStore()
        let root = RootViewModel(
            syncService: TestPaeoniaSyncService(),
            authService: FlowAuthService(),
            accessRouteService: ScriptedAccessRouteService([resolution]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: store,
            systemSideEffects: LiveRootSystemSideEffects(chatCache: cache)
        )
        root.applyAccessResolution(resolution, for: .test(id: user.uuidString, profileStatus: .complete))
        root.dismissPairingCelebration()

        #expect(store.awaitsFirstFlower(forCoupleID: coupleID))
        #expect(await waitUntil { model.firstFlower == .notYet })
        #expect(await cache.seenPartnerAnswers(ownerUserID: user).isEmpty)
    }

    /// Without a connection the user's answer is still on this phone and the partner's stays locked.
    @Test func anAnswerStillOnThePhoneHoldsTheAsks() async {
        let today = row(partnerAnswered: true)
        let model = await makeModel(rows: [today])
        model.sendingAnswers[today.instanceID] = .init(text: "The bakery", isHeldOnPhone: true)

        #expect(model.firstFlower == .onItsWay)
        #expect(model.afterSharing(awaitsFirstFlower: true) == .firstFlower)
    }

    /// A couple from an older version gets the ending only for the first day's question, with the
    /// partner's answer already there.
    @Test(arguments: [true, false]) func aCoupleFromAnOlderVersionKeepsTheFirstDaysEnding(closesFirstDay: Bool) async {
        let shared = row(answered: true, partnerAnswered: true, canRead: true)
        let model = await makeModel(rows: [shared])
        model.seenPartnerAnswerIDs = [shared.instanceID]

        let bothAnswered = model.afterSharing(awaitsFirstFlower: false, closesFirstDay: closesFirstDay)
        #expect(bothAnswered == (closesFirstDay ? .firstDayEnding : .asks))
        let stillWaiting = model.afterSharing(
            awaitsFirstFlower: false, closesFirstDay: closesFirstDay, awaitsPartner: true)
        #expect(stillWaiting == .asks)
    }

    private func makeModel(
        rows: [DailyQuestionRow], chatService: (any ThreadChatServicing)? = nil
    ) async -> DailyChallengeViewModel {
        let model = DailyChallengeViewModel(
            service: RecordingDailyChallengeService(snapshots: [makeDailySnapshot(rows: rows)]),
            operationProvider: FixedDailyChallengeOperationProvider(),
            draftStore: InMemoryDailyChallengeDraftStore(),
            mediaDraftStore: InMemoryDailyAnswerMediaDraftStore(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            chatService: chatService
        )
        await model.configure(currentUserID: TestDailyChallengeIDs.currentUser)
        return model
    }

    private func question(_ row: DailyQuestionRow) -> DailyChallengeQuestion? {
        makeDailySnapshot(rows: [row]).questions.first
    }

    private func row(
        answered: Bool = false, partnerAnswered: Bool = false, canRead: Bool = false, isToday: Bool = true
    ) -> DailyQuestionRow {
        dailyQuestionRow(
            coupleDayID: isToday ? TestDailyChallengeIDs.coupleDay : TestDailyChallengeIDs.previousCoupleDay,
            localDate: isToday ? "2026-06-27" : "2026-06-26",
            ownAnswerID: answered ? UUID() : nil,
            ownAnsweredAt: answered ? TestDailyChallengeIDs.answerDate : nil,
            partnerAnswerID: partnerAnswered ? UUID() : nil,
            partnerAnsweredAt: partnerAnswered ? TestDailyChallengeIDs.answerDate : nil,
            canViewPartnerAnswer: canRead,
            isCurrentDay: isToday
        )
    }
}

private extension AccessRouteResolution {
    static func paired(coupleID: UUID, acceptedInvite: Bool) -> AccessRouteResolution {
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
                    endedNoticeSeenAt: nil
                ),
                hasPendingInvite: false
            )
        )
    }
}
