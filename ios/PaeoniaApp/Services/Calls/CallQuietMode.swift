import Foundation

/// The quiet screen: a voice call in lower light, for two people who each do their own thing while nobody talks.
/// `docs/features/calling.md` has the decisions. It belongs to this phone alone, and changes only how the call looks.
/// The microphone, the sound and the partner's phone are as in every call.
nonisolated struct CallQuietMode: Equatable, Sendable {
    private(set) var isOn = false
    /// The call offers the quiet screen because both have been muted for a while (`CallEngine.followQuiet`).
    private(set) var isOffered = false
    /// A call offers it once, and not after the person used it.
    private(set) var mayOffer = true

    /// Returns whether it changed.
    mutating func set(_ isOn: Bool) -> Bool {
        guard isOn != self.isOn else { return false }
        (self.isOn, isOffered, mayOffer) = (isOn, false, false)
        return true
    }

    /// Shows the offer, the one time this call does.
    mutating func offer() {
        guard mayOffer else { return }
        (isOffered, mayOffer) = (true, false)
    }

    /// The person waved the offer away, or it is no longer true.
    mutating func dismissOffer() {
        isOffered = false
    }
}

/// What the wide button says about this person's microphone. It is the Mute button in another shape, so it goes by
/// `CallSession.isMuted` too, and never by a touch.
nonisolated enum CallQuietMicrophone: Equatable, Sendable {
    case off
    /// It is on, and the partner's phone gets the sound.
    case heard
    /// It is on, but nothing reaches the partner, such as while the phones look for each other or another call has
    /// the sound.
    case onUnheard
}

nonisolated extension CallSession {
    /// The quiet screen shows in place of the call's ordinary one.
    var showsQuiet: Bool {
        quiet.isOn && phase.isUnderWay
    }

    var quietMicrophone: CallQuietMicrophone {
        if isMuted { return .off }
        guard case .active = phase, hasAudio, !isWaitingForMicrophone else { return .onUnheard }
        return .heard
    }

    /// The call has no picture and nobody sleeps in it, so it may go quiet. A dark screen must not hide that a camera
    /// or a shared screen is on.
    var mayGoQuiet: Bool {
        phase.isUnderWay && !hasPicture && !sleep.isOn && screenShare == .off && !isWaitingForMicrophone
    }

    /// Something shows on either phone that the quiet screen would hide.
    var hasPicture: Bool {
        camera.isOn || isPartnerCameraOn || isSharingScreen || isPartnerSharingScreen
    }
}
