import CryptoKit
import Foundation

package nonisolated struct EncryptionResolution: Sendable {
    package let state: EncryptionAccessState
    package let session: EncryptionSession?
    let verifiedDirectory: EncryptionDirectory?

    package init(
        _ state: EncryptionAccessState, session: EncryptionSession? = nil,
        verifiedDirectory: EncryptionDirectory? = nil
    ) {
        self.state = state
        self.session = session
        self.verifiedDirectory = verifiedDirectory
    }
}

/// One instance per account, with one user action in flight. A PIN or device
/// signature always comes from locally authenticated material. Server discovery
/// by itself cannot turn a login into an approved device.
package actor EncryptionCoordinator {
    package struct Endpoint: Sendable {
        package let archive: PersonalArchive
        package let keys: InstallationKeys
        package let secret: SymmetricKey
        let cloud: Bool

        package init(archive: PersonalArchive, keys: InstallationKeys, secret: SymmetricKey, cloud: Bool) {
            self.archive = archive
            self.keys = keys
            self.secret = secret
            self.cloud = cloud
        }
    }

    package struct Pending: Sendable {
        package let request: EncryptionRequest
        package let code: TransferCode
        package let keys: InstallationKeys
        let proposed: PersonalArchive?
        let approver: EncryptionAccount
        package let owner: EncryptionAccount
        // These bytes are immutable across retries of this particular approval.
        package var staged: StagedReplacement?

        package init(
            request: EncryptionRequest,
            code: TransferCode,
            keys: InstallationKeys,
            proposed: PersonalArchive?,
            approver: EncryptionAccount,
            owner: EncryptionAccount,
            staged: StagedReplacement? = nil
        ) {
            self.request = request
            self.code = code
            self.keys = keys
            self.proposed = proposed
            self.approver = approver
            self.owner = owner
            self.staged = staged
        }
    }

    package struct StagedReplacement: Sendable {
        package let signature: Data
        package let replacement: VaultReplacement
        package let secret: SymmetricKey
    }

    package nonisolated let vault: EncryptionVault
    package let remote: any EncryptionRemote
    private let endOtherSignIns: @Sendable () async throws -> Void
    /// True while this installation signs out. A directory refresh in that
    /// window sees it signed out and must not list it again.
    package let signingOut: @Sendable () -> Bool
    package var pending: Pending?
    /// Kept across refreshes, so the recovery screen still says so after the
    /// next directory event. The person's next action clears it.
    package var declinedRequest: RecoveryScope?
    var recoveredItems: [UUID: [String: SymmetricKey]] = [:]
    private var busy = false

    package init(
        vault: EncryptionVault, remote: any EncryptionRemote,
        endOtherSignIns: @escaping @Sendable () async throws -> Void = { throw ContentProtectionError.locked },
        signingOut: @escaping @Sendable () -> Bool = { false }
    ) {
        self.vault = vault
        self.remote = remote
        self.endOtherSignIns = endOtherSignIns
        self.signingOut = signingOut
    }

    package func resolve(
        _ action: EncryptionAction = .refresh, cloudDeadline: ContinuousClock.Instant? = nil
    ) async throws -> EncryptionResolution {
        guard !busy else { throw CancellationError() }
        busy = true
        defer { busy = false }
        if case .refresh = action {} else { declinedRequest = nil }
        let pins = try vault.pins()
        let directory: EncryptionDirectory
        switch try await restoreOwner(fetch(), pins: pins, action: action) {
        case .current(let current): directory = current
        case .offer(let phase):
            pending = nil
            declinedRequest = nil
            return EncryptionResolution(.init(phase: phase))
        }
        if case .enableCloudRecovery(let device) = action {
            return try await enableCloudRecovery(on: device, in: directory, until: cloudDeadline)
        }
        let result = try await apply(action, to: directory)
        if case .recovery = result.state.phase {} else { declinedRequest = nil }
        return result
    }

    private func apply(
        _ action: EncryptionAction, to directory: EncryptionDirectory
    ) async throws -> EncryptionResolution {
        let account = try directory.account.current()
        switch action {
        case .refresh, .repair, .replaceDuringRepair:
            return try await refresh(directory, account: account)
        case .renewDevices(let archive):
            try await renewDevices(archive: archive, directory: directory)
        case .create:
            try await create(ifAbsent: account)
        case .request(let scope):
            return try await request(scope, directory: directory)
        case .cancelRequest:
            try await cancelRequest()
        case .startOver:
            try await startOver(account)
        case .recoverEarlier(let selection):
            try await recoverEarlier(selection, directory: directory)
        default:
            let endpoint = try requireInstallation(in: directory, account: account)
            try await authorized(action, directory: directory, endpoint: endpoint)
        }
        return try await unlock(fetch(), allowEnrollment: false)
    }

    private func create(ifAbsent account: EncryptionAccount?) async throws {
        guard account == nil, try !vault.containsRecoveryItem() else { throw ContentProtectionError.revoked }
        try Task.checkCancellation()
        let command = try vault.prepareCreation()
        try vault.remember(VaultReceipt(command), synchronize: false)
        try await remote.create(command)
    }

    private func cancelRequest() async throws {
        guard let pending else { return }
        if pending.staged != nil { try vault.stopApproval(pending.request.id) }
        self.pending = nil
        try await remote.decline(pending.request.id)
    }

    private func startOver(_ account: EncryptionAccount?) async throws {
        guard let account, try localEndpoint(account) == nil else { throw ContentProtectionError.wrongContext }
        let archive = try PersonalArchive.fresh(userID: vault.user, replacing: account)
        try await replace(account, with: archive, keys: InstallationKeys(), reason: .abandon)
    }

    private func refresh(
        _ directory: EncryptionDirectory, account: EncryptionAccount?
    ) async throws -> EncryptionResolution {
        if let pending {
            if account?.archiveID == pending.request.archiveID {
                return try await process(pending, directory: directory)
            }
            self.pending = nil
        }
        return try await unlock(directory, allowEnrollment: true)
    }

    package func fetch() async throws -> EncryptionDirectory {
        let current = try await remote.directory()
        try Task.checkCancellation()
        guard current.account.userID == vault.user else { throw ContentProtectionError.wrongContext }
        return current
    }

    /// Every new personal key, whether from removing devices, starting over
    /// or a partner's approval, first signs out this person's other
    /// installations. They hold the old key, and each one removes its data at
    /// its next launch. Nothing is staged or sent until that is confirmed.
    /// Only a deliberate change calls this. Replaying an exact signed receipt
    /// after a server restore must never sign people out.
    func signOutOtherInstallations() async throws {
        try await endOtherSignIns()
        try Task.checkCancellation()
    }

    package func replace(
        _ previous: EncryptionAccount, with archive: PersonalArchive,
        keys: InstallationKeys, reason: VaultReplacement.Reason, witness: EncryptionDevice? = nil
    ) async throws {
        let (change, secret) = try replacement(previous, archive: archive, keys: keys, reason: reason)
        try await signOutOtherInstallations()
        try stage(archive, keys: keys, secret: secret)
        try vault.remember(VaultReceipt(change), synchronize: false)
        if case .released(let request) = reason, let pending {
            try vault.stageApproval(for: change, request: request, issuer: pending.approver)
        }
        try Task.checkCancellation()
        if let witness {
            var record = VaultReceipt(change)
            guard record.evidence.kind == "rotate", record.evidence.previousDeviceID == witness.id else {
                throw ContentProtectionError.wrongContext
            }
            record.previousDevice = witness
            try await remote.restoreArchives(VaultRestoration(records: [record], archive: archive))
        } else {
            try await remote.replace(change)
        }
        pending = nil
        // A replacement deliberately stays device-only until the user has
        // removed any missing phones from their Apple Account.
        try vault.recordReplacement(VaultReceipt(change))
    }

    private func authorized(
        _ action: EncryptionAction, directory: EncryptionDirectory, endpoint: Endpoint
    ) async throws {
        let account = endpoint.archive.account
        switch action {
        case .decline(let id):
            guard directory.requests.contains(where: { $0.id == id }) else { throw ContentProtectionError.expired }
            try await remote.decline(id)
        case .approve(let id, let code):
            try await approve(id, code: code, directory: directory, endpoint: endpoint)
        case .verify(let code):
            try await verify(code, directory: directory, endpoint: endpoint)
        case .confirmPartner(let confirmation):
            let checked = try confirmation.checked(in: directory)
            try await verify(checked.code, scan: checked.scan, directory: directory, endpoint: endpoint)
        case .rotate:
            try vault.keepWitness(directory.account.device(endpoint.keys.id), synchronize: false)
            let next = try endpoint.archive.rotated(retaining: directory.coupleID)
            let keys = InstallationKeys()
            // Missing local verification evidence must never delay revocation.
            try? vault.prepareRotation(in: directory, current: endpoint, next: next.account, installation: keys.id)
            try await replace(account, with: next, keys: keys, reason: .rotate(endpoint.keys))
        default:
            throw ContentProtectionError.wrongContext
        }
    }

    private func approve(
        _ id: UUID, code: String, directory: EncryptionDirectory, endpoint: Endpoint
    ) async throws {
        let account = endpoint.archive.account
        guard let request = directory.requests.first(where: { $0.id == id }),
              let session = try await verified(directory, endpoint: endpoint).session else {
            throw ContentProtectionError.expired
        }
        try TransferCode(entered: code).validate(request, under: account)
        let contents: EncryptionRequest.Contents
        if request.scope == .personal {
            contents = try .personal(secret: endpoint.secret, pins: vault.pins())
        } else {
            if request.scope == .history {
                guard let installed = try directory.partner?.device(request.device.id),
                      installed.revokedAt == nil, installed.transcript == request.device.transcript else {
                    throw ContentProtectionError.unverified
                }
            }
            let grant = try await HistoryGrant.prepare(
                request: request, session: session, keys: endpoint.keys, remote: remote
            )
            contents = .partner(grant)
        }
        let approval = try request.authorize(
            code: code, on: endpoint.keys, session: session, approver: account, contents: contents
        )
        try await remote.approve(approval)
    }
}

extension EncryptionCoordinator {
    package struct CloudWriteFailure: Error {
        package let cause: any Error
        package var mayHaveSaved = false

        package init(cause: any Error, mayHaveSaved: Bool = false) {
            self.cause = cause
            self.mayHaveSaved = mayHaveSaved
        }
    }

    /// Resolve access before the local change. A second network request after
    /// Keychain confirmed the save could leave "Later" on screen indefinitely.
    private func enableCloudRecovery(
        on device: UUID, in directory: EncryptionDirectory, until deadline: ContinuousClock.Instant?
    ) async throws -> EncryptionResolution {
        let endpoint = try requireInstallation(in: directory, account: directory.account.current())
        guard device == endpoint.keys.id else { throw ContentProtectionError.staleRevision }
        let resolved = try await verified(directory, endpoint: endpoint)
        let archive = endpoint.archive.account.archiveID
        guard resolved.session?.identity.deviceID == device, resolved.session?.archiveID == archive else {
            throw ContentProtectionError.staleRevision
        }
        if endpoint.cloud { return resolved }
        let checked = resolved.verifiedDirectory ?? directory
        try synchronizeHistory(in: checked, until: deadline)
        try checkConsent(until: deadline)
        do {
            try vault.save(endpoint.secret, for: archive, synchronized: true)
        } catch let failure {
            // An insert can succeed just before protected data becomes unavailable.
            let saved: SymmetricKey?
            do {
                saved = try vault.secret(for: archive, synchronized: true)
            } catch {
                throw CloudWriteFailure(cause: failure, mayHaveSaved: true)
            }
            guard saved == endpoint.secret else { throw CloudWriteFailure(cause: failure) }
        }
        var state = resolved.state
        state.cloudRecoveryEnabled = true
        state.rotationRecovery = nil
        return EncryptionResolution(state, session: resolved.session, verifiedDirectory: resolved.verifiedDirectory)
    }

    private func checkConsent(until deadline: ContinuousClock.Instant?) throws {
        try Task.checkCancellation()
        if let deadline, ContinuousClock.now >= deadline { throw ContentProtectionError.staleRevision }
    }

    private func synchronizeHistory(
        in directory: EncryptionDirectory, until deadline: ContinuousClock.Instant?
    ) throws {
        let pins = try vault.pins()
        let hasHistory = try !directory.epochs.isEmpty && directory.partner?.current() != nil
        if hasHistory { _ = try directory.activePair() }
        do {
            try checkConsent(until: deadline)
            if hasHistory { try vault.rememberPredecessors(in: directory, synchronize: true) }
            try checkConsent(until: deadline)
            try vault.synchronizeReceipts(pins)
            for pin in pins {
                try checkConsent(until: deadline)
                try vault.record(pin, synchronize: true)
            }
        } catch ContentProtectionError.locked {
            throw CloudWriteFailure(cause: ContentProtectionError.locked)
        }
    }
}
