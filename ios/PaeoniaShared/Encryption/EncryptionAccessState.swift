import Foundation

/// Only presentation data leaves the account coordinator.
nonisolated struct EncryptionAccessState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case checking
        case setup
        case repair(Repair)
        case missingRepairKey(Repair)
        case recheckRelationship
        case renewDevices(archive: UUID)
        case recovery(partnerAvailable: Bool)
        case request(code: String, expires: Date, scope: RecoveryScope)
        case waitingForPartner
        case verify(code: String)
        case awaitingConfirmation(code: String)
        case ready
        case unavailable
    }

    struct Repair: Equatable, Sendable {
        let previous: String
        let latest: String

        func checkConfirmation(_ confirmed: Self) throws {
            guard self == confirmed else { throw ContentProtectionError.staleRevision }
        }
    }

    struct Device: Equatable, Sendable, Identifiable {
        let id: UUID
        let current: Bool
        let added: Date?
    }

    struct Request: Equatable, Sendable, Identifiable {
        let id: UUID
        let scope: RecoveryScope
        let expires: Date
    }

    struct EarlierKey: Equatable, Sendable {
        enum Method: Sendable { case combine, replace }
        let method: Method
        let current: UUID
        let source: UUID
    }

    var keyWasReplaced = false
    enum AutomaticCheck: String, Codable, Sendable { case invitation, continuity }
    var automaticCheck: AutomaticCheck?
    var waitingForInviteProposal = false
    var waitingForTypedReply = false
    var canCheckInstead: Bool { waitingForInviteProposal || waitingForTypedReply }

    mutating func waitForInvitation(_ route: PrivateInvitationRoute?, pair: VerifiedPair, code: String) {
        phase = .awaitingConfirmation(code: code)
        automaticCheck = .invitation
        guard pair.active == nil, let route else { return }
        waitingForInviteProposal = route.inviterID == pair.own.userID
        waitingForTypedReply = route.typed != nil && route.joinerID == pair.own.userID
    }

    mutating func endAutomaticCheck() {
        guard case let .awaitingConfirmation(code) = phase, canCheckInstead else { return }
        phase = .verify(code: code)
        automaticCheck = nil
        waitingForInviteProposal = false
        waitingForTypedReply = false
    }

    var needsOnlyTheirCode = false
    var comparison: PartnerComparison?
    var scannedHere = false
    var earlierKey: EarlierKey?
    /// A repeat check can compare codes on this phone. It cannot accept a
    /// changed key, edit the trust record or approve an installation.
    struct CheckedPair: Equatable, Sendable {
        let display: String
        let method: AutomaticCheck?
        let comparison: PartnerComparison
        private let expected: String

        init(_ pair: VerifiedPair, method: AutomaticCheck? = nil) throws {
            self.method = method
            comparison = try PartnerComparison(pair)
            display = try pair.code(from: pair.own.userID)
            expected = try pair.code(from: pair.peer.userID)
        }

        func matches(_ code: String) -> Bool {
            (try? VerificationCode.check(code, expected: expected)) != nil
        }
    }

    /// The displayed code identifies just this account. A partner change must
    /// also dismiss any open scanner and discard the previous comparison.
    struct VerificationScope: Hashable, Sendable {
        let couple: UUID
        private let own: String
        private let partner: String
        private let generation: Int
        private let predecessor: String

        init(_ pair: VerifiedPair) {
            couple = pair.coupleID
            own = pair.own.transcript.transcriptHash
            partner = pair.peer.transcript.transcriptHash
            generation = pair.active?.generation ?? pair.next
            predecessor = pair.active?.predecessor ?? pair.predecessor
        }

        var scansByDefault: Bool { own < partner }
        var isFirstConnection: Bool { generation == 1 }

        // A directory change must not turn a reported mismatch back into
        // an automatic check. The next confirmed generation starts afresh.
        var manualCheckKey: String {
            "manual-check1." + [couple.encryptionID, String(generation), predecessor]
                .joined(separator: ".").transcriptHash
        }

        func scanContext(showingHere: Bool, proposal: String?) -> String {
            [
                couple.encryptionID, String(generation), predecessor,
                showingHere ? own : partner, showingHere ? partner : own, proposal ?? "-"
            ].joined(separator: ".")
        }
    }

    enum Change: Equatable, Sendable {
        case own, partner, both, connection

        init?(since pin: EncryptionPin?, in pair: VerifiedPair) {
            guard let pin, pin.couple == pair.coupleID else { return nil }
            let own = pin.accountHash != pair.own.transcript.transcriptHash
            let peer = pin.partnerHash != pair.peer.transcript.transcriptHash
            switch (own, peer) {
            case (true, true): self = .both
            case (true, false): self = .own
            case (false, true): self = .partner
            case (false, false):
                guard pin.epoch != pair.active?.id else { return nil }
                self = .connection
            }
        }
    }

    var phase: Phase = .checking
    var devices: [Device] = []
    var requests: [Request] = []
    var checkedPair: CheckedPair?
    var verificationScope: VerificationScope?
    var change: Change?
    var canAskForEarlierHistory = false
    var cloudRecoveryEnabled = false
    var cloudSaveUnconfirmed = false
    /// The installation that just replaced the key. This choice never
    /// substitutes for checking the partner or opening the archive.
    enum RotationRecovery: Equatable, Sendable { case offer(UUID), later(UUID) }
    var rotationRecovery: RotationRecovery?
    var cloudRecoveryOffer: UUID? {
        guard case .offer(let device) = rotationRecovery else { return nil }
        return device
    }

    /// A pending choice can survive a directory refresh even if writing the
    /// local preference failed. It never applies to the next installation.
    mutating func deferCloudRecovery(for device: UUID?) {
        guard let device, cloudRecoveryOffer == device else { return }
        rotationRecovery = cloudSaveUnconfirmed ? nil : .later(device)
    }

    var earlierContent: EarlierContent?
    var ownImportRevision: UUID?
    var partnerImportRevision: UUID?
    var historyAccess: HistoryAccess?

    struct HistoryAccess: Equatable, Sendable {
        let archive: UUID
        let revision: UUID
        var priorArchives: Set<UUID> = []
        var personalHistoryIncomplete = false

        /// With no local receipt we still purge projections, but only revoke
        /// queued opt-ins if the verified chain identifies missing keys.
        func lostPersonalKey(after previous: UUID?) -> Bool {
            previous == nil ? personalHistoryIncomplete : losesAccess(to: previous)
        }

        func losesAccess(to previous: UUID?) -> Bool {
            guard let previous else { return true }
            return previous != archive && !priorArchives.contains(previous)
        }
    }

    enum EarlierContent: String, Sendable {
        case offered
        case active
    }
}

nonisolated enum EncryptionAction: Sendable {
    case refresh
    case create
    case repair(EncryptionAccessState.Repair)
    case replaceDuringRepair(EncryptionAccessState.Repair)
    case renewDevices(archive: UUID)
    case request(RecoveryScope)
    case cancelRequest
    case approve(request: UUID, code: String)
    case decline(request: UUID)
    case verify(code: String)
    case confirmPartner(PartnerConfirmation)
    case rotate
    case enableCloudRecovery(device: UUID)
    case recoverEarlier(EncryptionAccessState.EarlierKey)
    case startOver
}

nonisolated enum EncryptionAccessIssue: Equatable, Sendable {
    case unavailable
    case wrongCode
    case expired
    case revoked
    case cloudUnavailable
    case cloudUnconfirmed
    case signOutIncomplete
    case offline
}
