import CryptoKit
import Foundation

nonisolated struct EncryptionResolution: Sendable {
    let state: EncryptionAccessState
    let session: EncryptionSession?
    let verifiedDirectory: EncryptionDirectory?

    init(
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
actor EncryptionCoordinator {
    struct Endpoint: Sendable {
        let archive: PersonalArchive
        let keys: InstallationKeys
        let secret: SymmetricKey
        let cloud: Bool
    }

    struct Pending: Sendable {
        let request: EncryptionRequest
        let code: TransferCode
        let keys: InstallationKeys
        let proposed: PersonalArchive?
        let approver: EncryptionAccount
        let owner: EncryptionAccount
        // These bytes are immutable across retries of this particular approval.
        var staged: StagedReplacement?
    }

    struct StagedReplacement: Sendable {
        let signature: Data
        let replacement: VaultReplacement
        let secret: SymmetricKey
    }

    let vault: EncryptionVault
    let remote: any EncryptionRemote
    private let endOtherSignIns: @Sendable () async throws -> Void
    var pending: Pending?
    var recoveredItems: [UUID: [String: SymmetricKey]] = [:]
    private var busy = false

    init(
        vault: EncryptionVault, remote: any EncryptionRemote,
        endOtherSignIns: @escaping @Sendable () async throws -> Void = { throw ContentProtectionError.locked }
    ) {
        self.vault = vault
        self.remote = remote
        self.endOtherSignIns = endOtherSignIns
    }

    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        guard !busy else { throw CancellationError() }
        busy = true
        defer { busy = false }
        let pins = try vault.pins()
        let directory: EncryptionDirectory
        switch try await restoreOwner(fetch(), pins: pins, action: action) {
        case .current(let current): directory = current
        case .offer(let phase):
            pending = nil
            return EncryptionResolution(.init(phase: phase))
        }
        return try await apply(action, to: directory)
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

    func fetch() async throws -> EncryptionDirectory {
        let current = try await remote.directory()
        try Task.checkCancellation()
        guard current.account.userID == vault.user else { throw ContentProtectionError.wrongContext }
        return current
    }

    func replace(
        _ previous: EncryptionAccount, with archive: PersonalArchive,
        keys: InstallationKeys, reason: VaultReplacement.Reason, witness: EncryptionDevice? = nil
    ) async throws {
        let (change, secret) = try replacement(previous, archive: archive, keys: keys, reason: reason)
        if case .rotate = reason {
            // Only an explicitly authorized rotation. Replaying an exact
            // signed receipt after a server restore must never sign people out.
            try await endOtherSignIns()
            try Task.checkCancellation()
        }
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
        case .rotate:
            try vault.keepWitness(directory.account.device(endpoint.keys.id), synchronize: false)
            let next = try endpoint.archive.rotated(retaining: directory.coupleID)
            let keys = InstallationKeys()
            // Missing local verification evidence must never delay revocation.
            try? vault.prepareRotation(in: directory, current: endpoint, next: next.account, installation: keys.id)
            try await replace(account, with: next, keys: keys, reason: .rotate(endpoint.keys))
        case .enableCloudRecovery(let device):
            guard device == endpoint.keys.id else { throw ContentProtectionError.staleRevision }
            try enableCloudRecovery(in: directory, endpoint: endpoint)
        default:
            throw ContentProtectionError.wrongContext
        }
    }

    /// Distinguish an interrupted Keychain write or readback from an unavailable directory.
    struct CloudWriteFailure: Error {
        let cause: any Error
    }

    private func enableCloudRecovery(in directory: EncryptionDirectory, endpoint: Endpoint) throws {
        let pins = try vault.pins()
        if !directory.epochs.isEmpty, try directory.partner?.current() != nil {
            _ = try directory.activePair()
            try vault.rememberPredecessors(in: directory, synchronize: true)
        }
        try vault.synchronizeReceipts(pins)
        for pin in pins {
            try vault.record(pin, synchronize: true)
        }
        try Task.checkCancellation()
        do {
            try vault.save(endpoint.secret, for: endpoint.archive.account.archiveID, synchronized: true)
        } catch {
            throw CloudWriteFailure(cause: error)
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
