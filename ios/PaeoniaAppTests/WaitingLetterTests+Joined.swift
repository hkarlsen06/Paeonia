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

    /// The app's root with the celebration up for this test's couple.
    func root(
        _ letter: WaitingLetterModel, partner: PartnerName, acceptedInvite: Bool = false
    ) async -> RootView {
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        let paired = AccessRouteResolution.pairedForFlowTest(
            ownerUserID: owner, coupleID: couple, acceptedInvite: acceptedInvite, partner: partner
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
