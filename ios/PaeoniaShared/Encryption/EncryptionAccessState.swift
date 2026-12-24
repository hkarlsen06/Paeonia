import Foundation

/// Only presentation data leaves the account coordinator.
package nonisolated struct EncryptionAccessState: Equatable, Sendable {
    package enum Phase: Equatable, Sendable {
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

    package struct Repair: Equatable, Sendable {
        package let previous: String
        package let latest: String

        package init(previous: String, latest: String) {
            self.previous = previous
            self.latest = latest
        }

        func checkConfirmation(_ confirmed: Self) throws {
            guard self == confirmed else { throw ContentProtectionError.staleRevision }
        }
    }

    package struct Device: Equatable, Sendable, Identifiable {
        package let id: UUID
        package let current: Bool
        package let added: Date?

        package init(id: UUID, current: Bool, added: Date?) {
            self.id = id
            self.current = current
            self.added = added
        }
    }

    package struct Request: Equatable, Sendable, Identifiable {
        package let id: UUID
        package let scope: RecoveryScope
        package let expires: Date

        package init(id: UUID, scope: RecoveryScope, expires: Date) {
            self.id = id
            self.scope = scope
            self.expires = expires
        }
    }

    package struct EarlierKey: Equatable, Sendable {
        package enum Method: Sendable { case combine, replace }
        package let method: Method
        package let current: UUID
        package let source: UUID
    }

    package var keyWasReplaced = false
    /// The other device or the partner declined this device's last request. Shown
    /// on the recovery screen until the person tries a way in.
    package var declinedRequest: RecoveryScope?
    package enum AutomaticCheck: String, Codable, Sendable { case invitation, continuity }
    package var automaticCheck: AutomaticCheck?
    package var waitingForInviteProposal = false
    package var waitingForTypedReply = false
    package var canCheckInstead: Bool { waitingForInviteProposal || waitingForTypedReply }

    mutating func waitForInvitation(_ route: PrivateInvitationRoute?, pair: VerifiedPair, code: String) {
        phase = .awaitingConfirmation(code: code)
        automaticCheck = .invitation
        guard pair.active == nil, let route else { return }
        waitingForInviteProposal = route.inviterID == pair.own.userID
        waitingForTypedReply = route.typed != nil && route.joinerID == pair.own.userID
    }

    package mutating func endAutomaticCheck() {
        guard case let .awaitingConfirmation(code) = phase, canCheckInstead else { return }
        phase = .verify(code: code)
        automaticCheck = nil
        waitingForInviteProposal = false
        waitingForTypedReply = false
    }

    package var needsOnlyTheirCode = false
    package var comparison: PartnerComparison?
    package var scannedHere = false
    package var earlierKey: EarlierKey?
    /// A repeat check can compare codes on this phone. It cannot accept a
    /// changed key, edit the trust record or approve an installation.
    package struct CheckedPair: Equatable, Sendable {
        package let display: String
        package let method: AutomaticCheck?
        package let comparison: PartnerComparison
        private let expected: String

        package init(_ pair: VerifiedPair, method: AutomaticCheck? = nil) throws {
            self.method = method
            comparison = try PartnerComparison(pair)
            display = try pair.code(from: pair.own.userID)
            expected = try pair.code(from: pair.peer.userID)
        }

        package func matches(_ code: String) -> Bool {
            (try? VerificationCode.check(code, expected: expected)) != nil
        }
    }

    /// The displayed code identifies just this account. A partner change must
    /// also dismiss any open scanner and discard the previous comparison.
    package struct VerificationScope: Hashable, Sendable {
        package let couple: UUID
        private let own: String
        private let partner: String
        private let generation: Int
        private let predecessor: String

        package init(_ pair: VerifiedPair) {
            couple = pair.coupleID
            own = pair.own.transcript.transcriptHash
            partner = pair.peer.transcript.transcriptHash
            generation = pair.active?.generation ?? pair.next
            predecessor = pair.active?.predecessor ?? pair.predecessor
        }

        package var scansByDefault: Bool { own < partner }
        package var isFirstConnection: Bool { generation == 1 }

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

    package enum Change: Equatable, Sendable {
        case own, partner, both, connection

        package init?(since pin: EncryptionPin?, in pair: VerifiedPair) {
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

    package var phase: Phase = .checking
    package var devices: [Device] = []
    package var requests: [Request] = []
    package var checkedPair: CheckedPair?
    package var verificationScope: VerificationScope?
    package var change: Change?
    package var canAskForEarlierHistory = false
    package var cloudRecoveryEnabled = false
    package var cloudSaveUnconfirmed = false
    /// The installation that just replaced the key. This choice never
    /// substitutes for checking the partner or opening the archive.
    package enum RotationRecovery: Equatable, Sendable { case offer(UUID), later(UUID) }
    package var rotationRecovery: RotationRecovery?
    package var cloudRecoveryOffer: UUID? {
        guard case .offer(let device) = rotationRecovery else { return nil }
        return device
    }

    /// A pending choice can survive a directory refresh even if writing the
    /// local preference failed. It never applies to the next installation.
    package mutating func deferCloudRecovery(for device: UUID?) {
        guard let device, cloudRecoveryOffer == device else { return }
        rotationRecovery = cloudSaveUnconfirmed ? nil : .later(device)
    }

    package var historyAccess: HistoryAccess?

    package init(
        keyWasReplaced: Bool = false,
        declinedRequest: RecoveryScope? = nil,
        automaticCheck: AutomaticCheck? = nil,
        waitingForInviteProposal: Bool = false,
        waitingForTypedReply: Bool = false,
        needsOnlyTheirCode: Bool = false,
        comparison: PartnerComparison? = nil,
        scannedHere: Bool = false,
        earlierKey: EarlierKey? = nil,
        phase: Phase = .checking,
        devices: [Device] = [],
        requests: [Request] = [],
        checkedPair: CheckedPair? = nil,
        verificationScope: VerificationScope? = nil,
        change: Change? = nil,
        canAskForEarlierHistory: Bool = false,
        cloudRecoveryEnabled: Bool = false,
        cloudSaveUnconfirmed: Bool = false,
        rotationRecovery: RotationRecovery? = nil,
        historyAccess: HistoryAccess? = nil
    ) {
        self.keyWasReplaced = keyWasReplaced
        self.declinedRequest = declinedRequest
        self.automaticCheck = automaticCheck
        self.waitingForInviteProposal = waitingForInviteProposal
        self.waitingForTypedReply = waitingForTypedReply
        self.needsOnlyTheirCode = needsOnlyTheirCode
        self.comparison = comparison
        self.scannedHere = scannedHere
        self.earlierKey = earlierKey
        self.phase = phase
        self.devices = devices
        self.requests = requests
        self.checkedPair = checkedPair
        self.verificationScope = verificationScope
        self.change = change
        self.canAskForEarlierHistory = canAskForEarlierHistory
        self.cloudRecoveryEnabled = cloudRecoveryEnabled
        self.cloudSaveUnconfirmed = cloudSaveUnconfirmed
        self.rotationRecovery = rotationRecovery
        self.historyAccess = historyAccess
    }

    package struct HistoryAccess: Equatable, Sendable {
        package let archive: UUID
        package let revision: UUID
        var priorArchives: Set<UUID> = []
        var personalHistoryIncomplete = false

        /// With no local receipt we still purge projections, but only revoke
        /// queued opt-ins if the verified chain identifies missing keys.
        package func lostPersonalKey(after previous: UUID?) -> Bool {
            previous == nil ? personalHistoryIncomplete : losesAccess(to: previous)
        }

        package func losesAccess(to previous: UUID?) -> Bool {
            guard let previous else { return true }
            return previous != archive && !priorArchives.contains(previous)
        }
    }
}

package nonisolated enum EncryptionAction: Sendable {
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

package nonisolated enum EncryptionAccessIssue: Equatable, Sendable {
    case unavailable
    case wrongCode
    case expired
    case revoked
    case cloudUnavailable
    case cloudUnconfirmed
    case signOutIncomplete
    case offline
}
