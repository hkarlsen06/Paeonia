import Foundation
import Testing
@testable import PaeoniaApp

/// What the root makes of the person who joined, before and after the celebration.
extension WaitingLetterTests {
    /// Someone typed a nickname before the partner's phone had shared a name. They have seen nobody's
    /// name but their own words, so nothing asks them to give the letter.
    @Test func aNicknameIsNotTheNameOfThePersonWhoJoined() async {
        let model = written()
        model.follow(.init(owner: owner, couple: couple))

        let unnamed = await root(model, partner: PartnerName(accountName: nil, nickname: "Elena"))
        #expect(unnamed.viewModel.currentPartnerDisplayName == "Elena")
        #expect(unnamed.celebrationOpensUs)
        #expect(unnamed.waitingLetterPartner.name == nil)
        #expect(!unnamed.asksAboutWaitingLetter())
        #expect(!model.isGiving)
        #expect(model.greetsPartner)

        // The name comes, and it is somebody else's. The nickname doesn't hide it.
        let named = await root(model, partner: PartnerName(accountName: "Jonas", nickname: "Elena"))
        #expect(named.waitingLetterPartner.name == "Jonas")
        #expect(named.asksAboutWaitingLetter())
        #expect(model.isGiving)
    }

    enum Known: CaseIterable {
        /// They wrote a letter, and then they used their partner's code instead.
        case byCode
        /// A former partner came back while the letter waited for somebody.
        case fromBefore
    }

    /// The celebration counts as said, also before the name has come, because they know who it is.
    @Test(arguments: Known.allCases)
    func nobodyIsToldThatAPartnerTheyKnowIsHere(_ known: Known) async {
        let model = written()
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.greetsPartner)
        let app = await root(
            model, partner: PartnerName(accountName: nil, nickname: nil),
            acceptedInvite: known == .byCode, reunionDueAt: known == .fromBefore ? started : nil
        )
        #expect(app.viewModel.isPairingCelebrationPresented)
        #expect(app.viewModel.isReunionCelebration == (known == .fromBefore))
        app.dismissPairingCelebration()
        #expect(!model.greetsPartner)
        #expect(!model.isGiving)
        #expect(model.coupleToGive == couple)
    }

    /// The one who invited hasn't been told anything when the name is missing.
    @Test func someoneWhoInvitedIsStillToldWhenTheNameComesAfterTheCelebration() async {
        let model = written()
        model.follow(.init(owner: owner, couple: couple))
        await root(model, partner: PartnerName(accountName: nil, nickname: nil)).dismissPairingCelebration()
        #expect(model.greetsPartner)
    }

    /// Us says it for a whole visit. The next one, that day or the day after, is no time for it.
    @Test func theGreetingOnUsEndsWhenThePersonLeavesTheAppAfterSeeingIt() {
        let model = written()
        let here = WaitingLetterModel.Circumstances(owner: owner, couple: couple)
        var switching = here
        switching.isActive = false
        var away = switching
        away.isInBackground = true

        // They left before they had the card in front of them.
        model.follow(here)
        model.follow(away)
        model.follow(here)
        #expect(model.greetsPartner)

        // Something came over the app for a moment, such as a question from iOS.
        model.hasGreetedOnUs = true
        model.follow(switching)
        #expect(model.greetsPartner)

        model.follow(away)
        #expect(!model.greetsPartner)
        let tomorrow = self.model(now: started.addingTimeInterval(86_400))
        tomorrow.follow(here)
        #expect(!tomorrow.greetsPartner)
        #expect(tomorrow.coupleToGive == couple)
    }

    /// The app's root with the celebration up for this test's couple.
    func root(
        _ letter: WaitingLetterModel, partner: PartnerName, acceptedInvite: Bool = false,
        reunionDueAt: Date? = nil
    ) async -> RootView {
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        let paired = AccessRouteResolution.pairedForFlowTest(
            ownerUserID: owner, coupleID: couple, acceptedInvite: acceptedInvite, partner: partner,
            reunionDueAt: reunionDueAt
        )
        let viewModel = RootViewModel(
            syncService: TestPaeoniaSyncService(),
            authService: FlowAuthService(restoredSession: session),
            accessRouteService: ScriptedAccessRouteService([paired]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects()
        )
        await viewModel.start()
        var dependencies = RootFeatureDependencies(settingsPrivacyService: nil)
        dependencies.waitingLetterModel = letter
        return RootView(
            viewModel: viewModel,
            locationViewModel: LocationMapViewModel(
                visibilityStore: InMemoryLocationVisibilityRepository(),
                ownLocationStore: InMemoryOwnLocationSnapshotRepository(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository(),
                locationCapture: StubLocationCapture(error: CancellationError())
            ),
            widgetCanvasSync: NoOpWidgetCanvasSync(),
            widgetPushRegistration: NoOpWidgetPushRegistration(),
            featureDependencies: dependencies,
            allowsSystemIntegrations: false
        )
    }
}
