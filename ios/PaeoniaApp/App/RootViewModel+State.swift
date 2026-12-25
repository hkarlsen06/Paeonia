import Foundation

/// Read-only state derived from the route, for the views.
extension RootViewModel {
    var state: AppState {
        route.appState
    }

    var authRoute: AuthRoute {
        route.authRoute
    }

    var currentSession: AuthSession? {
        route.session
    }

    var currentPartnerName: PartnerName? {
        route.accessResolution?.partnerName
    }

    /// The partner's name as this person sees it. See `PartnerName`.
    var currentPartnerDisplayName: String? {
        currentPartnerName?.display
    }

    /// A former partner's wish to bring back what the two had, waiting for this person's answer.
    var currentRestoreRequest: RemoteRestoreRequest? {
        route.accessResolution?.snapshot.restoreRequest
    }

    var currentPartnerUserID: UUID? {
        route.accessResolution?.partnerUserID
    }

    var currentActiveCoupleID: UUID? {
        route.accessResolution?.activeCoupleID
    }

    /// The couple this phone's keys must belong to. Nil once the relationship ends,
    /// even while `currentActiveCoupleID` still names the ended couple.
    var keyedCoupleID: UUID? {
        route.accessResolution?.keyedCoupleID
    }

    /// The server has named a couple that what is on screen doesn't know, because the app opened
    /// without a connection before this phone had saved it. How that couple stands is then unknown.
    var routePredatesCouple: Bool {
        deviceOwnerStore.unsavedCoupleID.map { $0 != keyedCoupleID } ?? false
    }

    var currentRelationshipStartedOn: String? {
        route.accessResolution?.relationshipStartedOn
    }

    var currentOwnAccess: OwnAccess {
        route.accessResolution?.ownAccess ?? .nothing
    }

    var currentLapsedAccess: LapsedAccess {
        route.accessResolution?.lapsedAccess ?? .partnerCovered
    }

    var currentProfilePhotoAssetID: UUID? {
        currentSession?.profilePhotoAssetID
    }

    var currentCustomProfilePhotoAssetID: UUID? {
        currentSession?.customProfilePhotoAssetID
    }

    var currentProviderProfilePhotoAssetID: UUID? {
        currentSession?.providerProfilePhotoAssetID
    }

    var currentPartnerProfilePhotoAssetID: UUID? {
        route.accessResolution?.partnerProfilePhotoAssetID
    }

    /// Read on each render, so the ending notice appears on its day without a server change.
    var currentAccessNotice: AccessNotice? {
        guard let snapshot = route.accessResolution?.snapshot else { return nil }
        return AccessNotice(user: snapshot.userEntitlement, couple: snapshot.coupleEntitlement, now: .now)
    }
}
