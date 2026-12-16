import Foundation

/// Why checking or joining a partner's code did not work.
enum PairingJoinError: Equatable {
    case invalid
    case privateInvite
    /// The server turned the code down, and trying it again cannot help.
    case refused(PairingCodeRefusal)
    case checkFailed(PaeoniaFailure)
    case joinFailed(PaeoniaFailure)

    var banner: PaeoniaBannerContent {
        let timing: PaeoniaBannerTiming = switch self {
        case .checkFailed(.offline), .joinFailed(.offline): .untilOnline
        default: .standard
        }
        return .error(message: String(localized: message), timing: timing)
    }

    /// Only a phone without a connection is told to check it.
    var message: LocalizedStringResource {
        switch self {
        case .invalid:
            .pairingJoinErrorInvalid
        case .privateInvite:
            .pairingJoinErrorPrivateInvite
        case let .refused(refusal):
            refusal.message
        case let .checkFailed(failure):
            failure == .offline ? .pairingJoinErrorCheckFailed : .pairingJoinErrorCheckFailedLater
        case let .joinFailed(failure):
            failure == .offline ? .pairingJoinErrorJoinFailed : .pairingJoinErrorJoinFailedLater
        }
    }
}

/// Why the server turned a partner's code down for good.
nonisolated enum PairingCodeRefusal: String, Sendable {
    /// The code expired, was used or replaced, or never existed.
    case notFound
    /// The code is this person's own.
    case ownCode
    /// The first group found a two-group invitation. Never treat it as an older public code.
    case missingGroup

    var message: LocalizedStringResource {
        switch self {
        case .notFound:
            .pairingJoinErrorNotFound
        case .ownCode:
            .pairingJoinErrorOwnCode
        case .missingGroup:
            .pairingJoinErrorMissingGroup
        }
    }
}
