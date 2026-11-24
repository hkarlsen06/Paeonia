import Foundation

extension LocationMapViewModel {
    /// Picks what the map card shows. The partner's location only appears when
    /// you share, iOS lets Paeonia read your location, and the server reports
    /// the partner as visible, so the map is never one-sided. Until `partnerLocationDue`,
    /// a partner who shares but has sent no place yet still counts as loading, because
    /// their phone is about to send it (`LocationMapViewModel.partnerLocationGrace`). Right
    /// after you turn sharing on, the card keeps saying it is finding you meanwhile.
    static func resolveMapState(
        visibility: LocationVisibilitySnapshot?,
        ownLocation: OwnLocationSnapshot?,
        authorization: ForegroundLocationAuthorizationState = .authorized,
        isLocating: Bool = false,
        lastLookupFailed: Bool = false,
        partnerLocationDue: Date? = nil,
        now: Date = Date()
    ) -> CoupleMapState {
        // Nothing can be shared while iOS location access is off, so that is
        // the one thing worth telling the user, whatever else is stored.
        if authorization == .denied {
            return .locationAccessOff
        }
        // No snapshot means the server has not answered yet: a first pairing,
        // or a return from the paywall, which clears the cached location. The
        // server always answers with a snapshot, so asking the person to share
        // here would flash the wrong card for a moment.
        guard let visibility, visibility.viewerSharingEnabled else {
            return isLocating ? .locatingCurrent : visibility == nil ? .loading : .currentUnknown
        }
        // A pause hides both positions and needs no location of your own. Its end
        // is read on this phone's clock, so a pause that is over stops showing here
        // before the server's next answer.
        if let pausedUntil = visibility.pausedUntil(at: now) {
            return .sharingPaused(until: pausedUntil)
        }
        guard let current = ownLocation?.location else {
            return ownLocationMissingState(
                authorization: authorization,
                isLocating: isLocating,
                lastLookupFailed: lastLookupFailed
            )
        }

        let state = partnerState(visibility: visibility, current: current, now: now)
        if state == .waitingForPartnerLocation, let partnerLocationDue, partnerLocationDue > now {
            return isLocating ? .locatingCurrent : .loading
        }
        return state
    }

    /// What the card shows once you share and have a location of your own: the
    /// partner's side of the map.
    private static func partnerState(
        visibility: LocationVisibilitySnapshot,
        current: LocationPoint,
        now: Date
    ) -> CoupleMapState {
        switch visibility.visibilityState {
        case .visible:
            guard let partner = visibility.partnerLocation else {
                return .waitingForPartnerLocation
            }
            return .ready(
                current: current,
                partner: partner,
                // The server's stale flag only changes when a row is written, so
                // age comes from the capture time. The map views re-check it on a timer.
                partnerWasStaleAtLastRefresh: LocationDisplayRecency.resolve(
                    capturedAt: partner.capturedAt,
                    now: now
                ) == .stale
            )
        case .notSharing where visibility.partnerSharingEnabled:
            return .waitingForPartnerLocation
        case .unknown("local"), .viewerPaused:
            // The repositories write "local" when you just turned sharing on
            // and the server has not answered yet. `.viewerPaused` gets here
            // when your pause has just ended on this phone's clock.
            // The partner's own switch is still known from the last answer.
            return visibility.partnerSharingEnabled
                ? .waitingForPartnerLocation
                : .partnerUnknown(.notSharing)
        default:
            return .partnerUnknown(visibility.visibilityState)
        }
    }

    /// Sharing is on but this phone has no location yet. When iOS has not
    /// asked this phone yet, as after a fresh install, the card asks to share,
    /// which leads to that question. The card says it can't find you only
    /// after a lookup came back empty. Before that the location is on its way:
    /// after the paywall, the server's sharing choice arrives a moment before
    /// the first lookup starts, and the notice would flash for those frames.
    private static func ownLocationMissingState(
        authorization: ForegroundLocationAuthorizationState,
        isLocating: Bool,
        lastLookupFailed: Bool
    ) -> CoupleMapState {
        if isLocating {
            return .locatingCurrent
        }
        if authorization == .notDetermined {
            return .currentUnknown
        }
        return lastLookupFailed ? .currentLocationMissing : .loading
    }
}
