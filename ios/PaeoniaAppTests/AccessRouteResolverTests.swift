import Foundation
import Testing
@testable import PaeoniaApp

struct AccessRouteResolverTests {
    private let resolver = AccessRouteResolver()

    @Test func noRelationshipWithoutEntitlementStaysLimited() {
        let route = resolver.route(for: .test(userEntitlement: .notEntitled()))

        #expect(route == .limitedAuthenticated)
        #expect(route.appState == .limitedAuthenticated)
    }

    @Test func directEntitlementWithoutRelationshipRoutesToUnpaired() {
        let route = resolver.route(for: .test(userEntitlement: .entitled()))

        #expect(route == .unpaired)
        #expect(route.appState == .unpaired)
    }

    @Test func pendingInviteRoutesToInvitePending() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .entitled(),
                hasPendingInvite: true
            )
        )

        #expect(route == .invitePending)
        #expect(route.appState == .invitePending)
    }

    @Test func pendingInviteWithoutEntitlementStaysLimitedAuthenticated() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .notEntitled(),
                hasPendingInvite: true
            )
        )

        #expect(route == .limitedAuthenticated)
        #expect(route.appState == .limitedAuthenticated)
    }

    @Test func capturedIncomingInviteOverridesEntitledUnpairedDestination() {
        let resolver = PendingJoinInviteFlowResolver()

        #expect(
            resolver.shouldPresentInviteAcceptance(
                for: .unpaired,
                pendingInviteCode: "01ABCD"
            )
        )
        #expect(
            resolver.shouldPresentInviteAcceptance(
                for: .invitePending,
                pendingInviteCode: "01ABCD"
            )
        )
    }

    @Test func capturedIncomingInviteWaitsThroughAuthAndProfileSetup() {
        let resolver = PendingJoinInviteFlowResolver()

        #expect(
            !resolver.shouldPresentInviteAcceptance(
                for: .unauthenticated,
                pendingInviteCode: "01ABCD"
            )
        )
        #expect(
            !resolver.shouldPresentInviteAcceptance(
                for: .onboarding,
                pendingInviteCode: "01ABCD"
            )
        )
        #expect(
            resolver.shouldPresentInviteAcceptance(
                for: .limitedAuthenticated,
                pendingInviteCode: "01ABCD"
            )
        )
    }

    /// A saved partner code shows the join screen in place of the paywall.
    /// Joining a partner whose subscription has lapsed pairs the couple without
    /// access, and that couple gets the paywall even if the code is still saved.
    @Test func aPartnersCodeReplacesThePaywallOnlyBeforePairing() {
        let resolver = PendingJoinInviteFlowResolver()

        #expect(resolver.shouldPresentInviteAcceptance(for: .limitedAuthenticated, pendingInviteCode: "01ABCD"))
        #expect(!resolver.shouldPresentInviteAcceptance(for: .limitedAuthenticated, pendingInviteCode: nil))
        #expect(!resolver.shouldPresentInviteAcceptance(for: .pairedPaywalled, pendingInviteCode: "01ABCD"))
    }

    @Test func malformedOrCompletedIncomingInviteDoesNotOverrideRouting() {
        let resolver = PendingJoinInviteFlowResolver()

        #expect(
            !resolver.shouldPresentInviteAcceptance(
                for: .unpaired,
                pendingInviteCode: "short"
            )
        )
        #expect(
            !resolver.shouldPresentInviteAcceptance(
                for: .paired,
                pendingInviteCode: "01ABCD"
            )
        )
    }

    @Test func aBannedAccountRoutesToTheClosedScreenWhateverElseItHas() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .entitled(),
                relationshipState: .active(),
                hasPendingInvite: true,
                isBanned: true
            )
        )

        #expect(route == .accountClosed)
        #expect(route.appState == .accountClosed)
    }

    @Test func activeRelationshipWithCoupleEntitlementRoutesToPaired() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .entitled(),
                coupleEntitlement: .entitled(),
                relationshipState: .active()
            )
        )

        #expect(route == .paired)
        #expect(route.appState == .paired)
    }

    @Test func activeRelationshipWithoutCoupleCoverageRoutesToPaywall() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .entitled(),
                coupleEntitlement: .notEntitled(),
                relationshipState: .active()
            )
        )

        #expect(route == .pairedPaywalled)
        #expect(route.appState == .pairedPaywalled)
    }

    @Test func endedNoticePendingRelationshipRoutesToEndedNotice() {
        let route = resolver.route(
            for: .test(
                userEntitlement: .entitled(),
                coupleEntitlement: .entitled(),
                relationshipState: .endedNoticePending()
            )
        )

        #expect(route == .relationshipEndedNotice)
        #expect(route.appState == .relationshipEndedNotice)
    }

    @Test func reportingFollowsThePartnerAndTheRetentionDeadlineWithoutCheckingPayment() throws {
        let active = RemoteRelationshipState.active()
        let ended = RemoteRelationshipState.endedNoticePending()
        let deadline = try #require(ended.deleteAfter)

        #expect(ReportablePartner(active)?.id == active.partnerUserID)
        let former = try #require(ReportablePartner(ended, now: deadline.addingTimeInterval(-1)))
        #expect(former.isFormer)
        #expect(former.id == ended.partnerUserID)
        #expect(ReportablePartner(ended, now: deadline) == nil)
        #expect(ReportablePartner(nil) == nil)
    }

    @Test func ownAccessSeparatesAnAppStoreSubscriptionFromAGrantAndFromNothing() {
        let review = RemoteUserEntitlement(
            userID: UUID(),
            isEntitled: true,
            source: "review_grant",
            status: "active",
            productID: nil,
            billingPeriod: nil,
            currentPeriodEnd: nil,
            updatedAt: nil
        )

        #expect(OwnAccess(.entitled()) == .appStoreSubscription)
        #expect(OwnAccess(review) == .grant)
        #expect(OwnAccess(.notEntitled()) == .nothing)
        #expect(OwnAccess(nil) == .nothing)
    }

    @Test func lapsedAccessTellsThePayerFromThePartnerTheyCovered() {
        func entitlement(source: String, status: String, isEntitled: Bool = false) -> RemoteUserEntitlement {
            RemoteUserEntitlement(
                userID: UUID(),
                isEntitled: isEntitled,
                source: source,
                status: status,
                productID: nil,
                billingPeriod: nil,
                currentPeriodEnd: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: nil
            )
        }

        #expect(LapsedAccess(nil) == .partnerCovered)
        #expect(LapsedAccess(.notEntitled()) == .partnerCovered)
        #expect(LapsedAccess(entitlement(source: "review_grant", status: "expired")) == .partnerCovered)
        #expect(LapsedAccess(entitlement(source: "storekit", status: "expired")) == .subscriptionEnded)
        #expect(LapsedAccess(entitlement(source: "storekit", status: "refunded")) == .subscriptionEnded)
        #expect(LapsedAccess(entitlement(source: "storekit", status: "revoked")) == .subscriptionEnded)
        #expect(LapsedAccess(entitlement(source: "storekit", status: "billing_retry")) == .paymentFailed)
        // An App Store row still counts as their own subscription while it is active.
        #expect(LapsedAccess(.entitled()) == .subscriptionEnded)
    }
}

private extension AccessRouteSnapshot {
    static func test(
        userEntitlement: RemoteUserEntitlement? = nil,
        coupleEntitlement: RemoteCoupleEntitlement? = nil,
        relationshipState: RemoteRelationshipState? = nil,
        hasPendingInvite: Bool = false,
        isBanned: Bool = false
    ) -> AccessRouteSnapshot {
        AccessRouteSnapshot(
            userEntitlement: userEntitlement,
            coupleEntitlement: coupleEntitlement,
            relationshipState: relationshipState,
            hasPendingInvite: hasPendingInvite,
            isBanned: isBanned
        )
    }
}

private extension RemoteUserEntitlement {
    static func entitled() -> RemoteUserEntitlement {
        RemoteUserEntitlement(
            userID: UUID(),
            isEntitled: true,
            source: "storekit",
            status: "active",
            productID: UUID(),
            billingPeriod: nil,
            currentPeriodEnd: Date(timeIntervalSince1970: 2_000_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    static func notEntitled() -> RemoteUserEntitlement {
        RemoteUserEntitlement(
            userID: UUID(),
            isEntitled: false,
            source: nil,
            status: nil,
            productID: nil,
            billingPeriod: nil,
            currentPeriodEnd: nil,
            updatedAt: nil
        )
    }
}

private extension RemoteCoupleEntitlement {
    static func entitled() -> RemoteCoupleEntitlement {
        RemoteCoupleEntitlement(
            coupleID: UUID(),
            isEntitled: true,
            coveringUserID: UUID(),
            source: "storekit",
            status: "active",
            productID: UUID(),
            billingPeriod: nil,
            currentPeriodEnd: Date(timeIntervalSince1970: 2_000_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    static func notEntitled() -> RemoteCoupleEntitlement {
        RemoteCoupleEntitlement(
            coupleID: UUID(),
            isEntitled: false,
            coveringUserID: nil,
            source: nil,
            status: nil,
            productID: nil,
            billingPeriod: nil,
            currentPeriodEnd: nil,
            updatedAt: nil
        )
    }
}

private extension RemoteRelationshipState {
    static func active() -> RemoteRelationshipState {
        test(
            relationshipStatus: .active,
            memberStatus: .active,
            endedNoticeSeenAt: nil
        )
    }

    static func endedNoticePending() -> RemoteRelationshipState {
        test(
            relationshipStatus: .ended,
            memberStatus: .endedNoticePending,
            endedNoticeSeenAt: nil
        )
    }

    static func test(
        relationshipStatus: RemoteRelationshipStatus,
        memberStatus: RemoteRelationshipMemberStatus,
        endedNoticeSeenAt: Date?
    ) -> RemoteRelationshipState {
        RemoteRelationshipState(
            coupleID: UUID(),
            relationshipStatus: relationshipStatus,
            memberStatus: memberStatus,
            acceptedInvite: false,
            partnerUserID: UUID(),
            partnerAccountName: "Riley",
            partnerProfilePhotoAssetID: nil,
            startedOn: "2026-06-23",
            endedAt: relationshipStatus == .ended
                ? Date(timeIntervalSince1970: 1_800_000_000)
                : nil,
            deleteAfter: relationshipStatus == .ended
                ? Date(timeIntervalSince1970: 1_900_000_000)
                : nil,
            endedNoticeSeenAt: endedNoticeSeenAt
        )
    }
}
