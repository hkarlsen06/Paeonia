import Foundation

nonisolated enum AccessRoute: Equatable, Sendable {
    case limitedAuthenticated
    case unpaired
    case invitePending
    case paired
    case pairedPaywalled
    case relationshipEndedNotice
    /// Paeonia banned this account.
    case accountClosed

    var appState: AppState {
        switch self {
        case .limitedAuthenticated:
            .limitedAuthenticated
        case .unpaired:
            .unpaired
        case .invitePending:
            .invitePending
        case .paired:
            .paired
        case .pairedPaywalled:
            .pairedPaywalled
        case .relationshipEndedNotice:
            .relationshipEndedNotice
        case .accountClosed:
            .accountClosed
        }
    }
}

nonisolated struct AccessRouteSnapshot: Equatable, Sendable {
    let userEntitlement: RemoteUserEntitlement?
    let coupleEntitlement: RemoteCoupleEntitlement?
    let relationshipState: RemoteRelationshipState?
    /// A former partner asked through this person's invite to bring back what the two had.
    let restoreRequest: RemoteRestoreRequest?
    let hasPendingInvite: Bool
    let isBanned: Bool

    nonisolated init(
        userEntitlement: RemoteUserEntitlement?,
        coupleEntitlement: RemoteCoupleEntitlement?,
        relationshipState: RemoteRelationshipState?,
        restoreRequest: RemoteRestoreRequest? = nil,
        hasPendingInvite: Bool,
        isBanned: Bool = false
    ) {
        self.userEntitlement = userEntitlement
        self.coupleEntitlement = coupleEntitlement
        self.relationshipState = relationshipState
        self.restoreRequest = restoreRequest
        self.hasPendingInvite = hasPendingInvite
        self.isBanned = isBanned
    }
}

nonisolated struct AccessRouteResolution: Equatable, Sendable {
    let route: AccessRoute
    let snapshot: AccessRouteSnapshot

    nonisolated init(route: AccessRoute, snapshot: AccessRouteSnapshot) {
        self.route = route
        self.snapshot = snapshot
    }

    /// What this person calls their partner. Nil without a relationship.
    var partnerName: PartnerName? {
        snapshot.relationshipState?.partnerName
    }

    var partnerUserID: UUID? {
        snapshot.relationshipState?.partnerUserID
    }

    var activeCoupleID: UUID? {
        snapshot.relationshipState?.coupleID
    }

    /// The couple this phone's keys must belong to before it shows protected content.
    /// The server keeps sending an ended relationship, but the device directory drops
    /// its couple, so after a departure the keys belong to no couple.
    var keyedCoupleID: UUID? {
        guard let state = snapshot.relationshipState, state.isActiveRelationship else { return nil }
        return state.coupleID
    }

    var partnerProfilePhotoAssetID: UUID? {
        snapshot.relationshipState?.partnerProfilePhotoAssetID
    }

    /// The day the relationship started (`couples.started_on`) as an `yyyy-MM-dd`
    /// string, used to count down to the couple's next milestone.
    var relationshipStartedOn: String? {
        snapshot.relationshipState?.startedOn
    }

    /// What this person has without their partner's subscription.
    var ownAccess: OwnAccess {
        OwnAccess(snapshot.userEntitlement)
    }

    /// Whether this person paid, for the paywall after the couple's access lapsed.
    var lapsedAccess: LapsedAccess {
        LapsedAccess(snapshot.userEntitlement)
    }

    /// This person joined with the partner's invite code.
    var acceptedInvite: Bool {
        snapshot.relationshipState?.acceptedInvite ?? false
    }

    /// The server recorded that this person finished the celebration and the first
    /// day sequence in this couple, on any phone.
    var hasFinishedFirstDay: Bool {
        snapshot.relationshipState?.firstDayFinishedAt != nil
    }

    /// The couple came back through a restore and this person has not seen the
    /// celebration for it yet. Nil otherwise.
    var dueReunionCelebration: ReunionCelebration? {
        guard route == .paired,
              let state = snapshot.relationshipState,
              let dueAt = state.reunionCelebrationDueAt
        else {
            return nil
        }
        return ReunionCelebration(coupleID: state.coupleID, dueAt: dueAt)
    }
}

/// One restore of a couple that this person still has to see celebrated. A later
/// restore of the same couple has a new `dueAt`, so it is celebrated again.
nonisolated struct ReunionCelebration: Hashable, Sendable {
    let coupleID: UUID
    let dueAt: Date
}

nonisolated struct AccessRouteResolver: Sendable {
    /// The route and snapshot for what the server answered. `hasPendingInvite`
    /// comes from this phone, since the server does not know about a saved code.
    func resolution(
        for access: RemoteAccessSnapshot,
        hasPendingInvite: Bool
    ) -> AccessRouteResolution {
        let snapshot = AccessRouteSnapshot(
            userEntitlement: access.userEntitlement,
            coupleEntitlement: access.coupleEntitlement,
            relationshipState: access.relationshipState,
            restoreRequest: access.restoreRequest,
            hasPendingInvite: hasPendingInvite,
            isBanned: access.isBanned
        )
        return AccessRouteResolution(route: route(for: snapshot), snapshot: snapshot)
    }

    func route(for snapshot: AccessRouteSnapshot) -> AccessRoute {
        if snapshot.isBanned {
            return .accountClosed
        }

        if let relationshipState = snapshot.relationshipState {
            if relationshipState.needsEndedNotice {
                return .relationshipEndedNotice
            }

            if relationshipState.isActiveRelationship {
                return snapshot.coupleEntitlement?.isEntitled == true
                    ? .paired
                    : .pairedPaywalled
            }
        }

        if snapshot.hasPendingInvite && snapshot.userEntitlement?.isEntitled == true {
            return .invitePending
        }

        if snapshot.userEntitlement?.isEntitled == true {
            return .unpaired
        }

        return .limitedAuthenticated
    }
}

/// Decides when a saved partner code takes precedence over the ordinary post-auth
/// destination. The root then shows the join screen instead of the paywall or the
/// invite screen, so someone with a partner's code finishes joining first.
nonisolated struct PendingJoinInviteFlowResolver: Sendable {
    func shouldPresentInviteAcceptance(
        for state: AppState,
        pendingInviteCode: String?
    ) -> Bool {
        guard let pendingInviteCode,
              (try? PairingInviteCode.normalized(pendingInviteCode)) != nil
        else {
            return false
        }

        return switch state {
        case .limitedAuthenticated, .unpaired, .invitePending:
            true
        case .launching,
             .unauthenticated,
             .onboarding,
             .paired,
             .pairedPaywalled,
             .relationshipEndedNotice,
             .accountClosed,
             .deletingAccount:
            false
        }
    }
}
