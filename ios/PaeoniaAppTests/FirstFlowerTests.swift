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
