import Foundation

/// What the call says for a few seconds about a share that did not start or ended without the
/// person's own tap (`CallSession.shareNotice`).
nonisolated enum CallShareNotice: Equatable, Sendable {
    /// The system's picker can't show, such as when screen recording is restricted, so trying again
    /// would not help.
    case unavailable
    /// The picker failed, or the stream did not start in time.
    case didNotStart
    /// The system stopped this person's share.
    case stopped
    /// Sleep mode stopped this person's share. Said once sleep mode is off, because its screen covers the call.
    case stoppedForSleep
    /// The partner started a share, which took over this person's.
    case partnerSharing
    /// The partner stopped sharing their screen.
    case partnerStopped

    func text(partnerName: String) -> LocalizedStringResource {
        switch self {
        case .unavailable: .callsSharingUnavailable
        case .didNotStart: .callsSharingFailed
        case .stopped: .callsSharingStopped
        case .stoppedForSleep: .callsSharingStoppedForSleep
        case .partnerSharing: .callsSharingPartnerTookOver(partnerName)
        case .partnerStopped: .callsSharingPartnerStopped(partnerName)
        }
    }
}
