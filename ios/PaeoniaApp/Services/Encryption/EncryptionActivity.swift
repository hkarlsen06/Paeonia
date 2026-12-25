import Foundation

/// A directory read disables concurrent changes. Only the control the
/// person used should look like it is submitting a decision.
nonisolated enum EncryptionActivity: Equatable {
    case observing, refreshing, settingUp, removing, savingKey, approving, verifying, startingOver
    case updatingRequest

    init(_ action: EncryptionAction, userInitiated: Bool) {
        switch action {
        case .refresh: self = userInitiated ? .refreshing : .observing
        case .create, .repair: self = .settingUp
        case .rotate, .renewDevices: self = .removing
        case .enableCloudRecovery: self = .savingKey
        case .approve: self = .approving
        case .verify, .confirmPartner: self = .verifying
        case .startOver, .replaceDuringRepair: self = .startingOver
        case .request, .cancelRequest, .decline, .recoverEarlier: self = .updatingRequest
        }
    }
}

/// Only a completed action on this installation explains a new code.
/// A refresh or a key that appeared in iCloud alone can't tell us why.
nonisolated enum EncryptionDeviceChange: Equatable {
    case signedOutOthers(UUID)
    case startedOver(UUID)

    static func next(
        after previous: Self?, activity: EncryptionActivity?,
        from old: EncryptionAccessState, to new: EncryptionAccessState
    ) -> Self? {
        if let change = Self(activity, state: new) { return change }
        guard old.verificationScope == new.verificationScope else { return nil }
        return previous
    }

    init?(_ activity: EncryptionActivity?, state: EncryptionAccessState) {
        guard let device = state.devices.first(where: \.current)?.id else { return nil }
        switch activity {
        case .removing where state.cloudRecoveryOffer == device: self = .signedOutOthers(device)
        case .startingOver: self = .startedOver(device)
        default: return nil
        }
    }
}

extension EncryptionAccess {
    var isWorking: Bool { activity != nil }

    func canOpen(user: UUID, couple: UUID?) -> Bool {
        guard userID == user, state.phase == .ready, state.cloudRecoveryOffer == nil,
              offlineMembership == nil,
              let identity = activeIdentity, identity.userID == user,
              (try? encryption.requireOnlineIdentity()) == identity else { return false }
        return couple == nil || identity.coupleID == couple
    }

    func canReadOffline(_ member: OfflineMembership?) -> Bool {
        guard let member, offlineMembership == member, encryption.isOffline, state.phase == .ready,
              let identity = activeIdentity, member.matches(identity) else { return false }
        return (try? encryption.requireIdentity()) == identity
    }

    /// The incoming list contains requests this device can approve. The
    /// requester watches its own approval only until the challenge expires.
    func waitForApproval() async {
        guard case .request(_, let expires, _) = state.phase else { return }
        let token = generation
        while token == generation, !Task.isCancelled {
            guard case .request = state.phase else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard token == generation else { return }
            await perform(.refresh)
            if expires <= .now { return }
        }
    }
}

extension EncryptionAction {
    var isCloudSave: Bool {
        if case .enableCloudRecovery = self { return true }
        return false
    }

    /// These failures leave the current approval intact. A Keychain error
    /// must come from saving the key, never from a directory fetch.
    func recoverableIssue(_ error: any Error, in phase: EncryptionAccessState.Phase) -> EncryptionAccessIssue? {
        if case .enableCloudRecovery = self { return EncryptionCloudSave.failure(error) }
        if error is OtherDeviceSignIns.Incomplete { return .signOutIncomplete }
        if case ContentProtectionError.unverified = error {
            switch self {
            case .approve, .verify, .confirmPartner: return .wrongCode
            default: break
            }
        }
        if case ContentProtectionError.expired = error { return .expired }
        if PaeoniaFailure(error) == .offline { return .offline }
        if case .request = phase { return .unavailable }
        return Self.missedTheServer(error) ? .unavailable : nil
    }

    /// The call did not reach Paeonia or its reply never came back: no connection, a timeout, or
    /// a gateway error such as a proxy's 502. Like a timeout, it says nothing about this device.
    static func missedTheServer(_ error: any Error) -> Bool {
        if error is URLError { return true }
        guard case let PaeoniaConvexError.http(status, _) = error else { return false }
        return status >= 500 || status == 408 || status == 429
    }

    /// The rotation screen already presents the error beside Retry. A second
    /// message can cover the way back to recovery on the following screen.
    nonisolated func reportsFailureInline(in state: EncryptionAccessState) -> Bool {
        guard case .enableCloudRecovery(let device) = self else { return false }
        switch state.rotationRecovery {
        case .offer(device): return true
        case .later(device): return state.phase != .ready
        default: return false
        }
    }
}
