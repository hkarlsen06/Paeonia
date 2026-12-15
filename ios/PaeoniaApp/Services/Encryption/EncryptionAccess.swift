import Foundation
import Observation

/// Owns the live device subscription separately from feature feeds. A user who
/// cannot open their account yet must still be able to recover it.
@MainActor
@Observable
final class EncryptionAccess {
    static let shared = EncryptionAccess()

    private(set) var state = EncryptionAccessState()
    private(set) var issue: EncryptionAccessIssue?
    private(set) var activity: EncryptionActivity?
    private(set) var deviceChange: EncryptionDeviceChange?
    private(set) var lastChecked: Date?
    private(set) var needsConnection = false
    private(set) var userID: UUID?
    private(set) var activeIdentity: EncryptionIdentity?
    private(set) var offlineMembership: OfflineMembership?
    private(set) var importProgress: LegacyImportProgress?
    private(set) var incompleteImport = false
    private var deferredImport: EncryptionIdentity?
    private var deferredRecoveryDevice: UUID?
    @ObservationIgnored private var importing: Task<Void, Never>?
    @ObservationIgnored private var coordinator: EncryptionCoordinator?
    @ObservationIgnored private(set) var generation = UUID()
    @ObservationIgnored private var cloudSave = EncryptionCloudSave()
    private let consentLifetime: Duration
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var eligibility: (@MainActor () async -> OfflineMembership?)?
    typealias PrepareHistory = @MainActor (EncryptionIdentity, EncryptionAccessState) async throws -> Void
    @ObservationIgnored private var prepareHistory: PrepareHistory?
    @ObservationIgnored private var hasSeenDirectory = false
    private let encryption: PaeoniaEncryption
    private let approvals: OfflineApprovalStore

    init(
        encryption: PaeoniaEncryption = .shared,
        approvals: OfflineApprovalStore = .shared,
        coordinator: EncryptionCoordinator? = nil,
        consentLifetime: Duration = .seconds(30)
    ) {
        self.encryption = encryption
        self.approvals = approvals
        self.coordinator = coordinator
        self.consentLifetime = consentLifetime
    }

    func clearIssue() { issue = nil }

    var savingKey: Bool { cloudSave.pending }

    func cancelCloudSave() { cloudSave.cancel() }

    func requireRefresh(because reason: EncryptionAccessIssue = .unavailable) {
        lock()
        state.phase = .unavailable
        issue = reason
    }

    func close() {
        lastChecked = nil
        needsConnection = false
        importing?.cancel()
        importing = nil
        incompleteImport = false
        importProgress = nil
        deferredImport = nil
        deferredRecoveryDevice = nil
        generation = UUID()
        coordinator = nil
        eligibility = nil
        prepareHistory = nil
        userID = nil
        state = EncryptionAccessState()
        issue = nil
        activity = nil
        needsRefresh = false
        lock()
        cloudSave = EncryptionCloudSave()
    }

    func canOpen(user: UUID, couple: UUID?) -> Bool {
        guard userID == user, state.phase == .ready, state.cloudRecoveryOffer == nil,
              !offersImport, offlineMembership == nil,
              let identity = activeIdentity, identity.userID == user,
              (try? encryption.requireOnlineIdentity()) == identity else { return false }
        return couple == nil || identity.coupleID == couple
    }

    func canReadOffline(_ member: OfflineMembership?) -> Bool {
        guard let member, offlineMembership == member, encryption.isOffline, state.phase == .ready,
              let identity = activeIdentity, member.matches(identity) else { return false }
        return (try? encryption.requireIdentity()) == identity
    }

    var offersImport: Bool {
        state.phase == .ready && state.cloudRecoveryOffer == nil && state.earlierContent != nil &&
            activeIdentity != nil && activeIdentity != deferredImport
    }

    func showImport() { deferredImport = nil }

    func deferImport() {
        guard !isWorking else { return }
        deferredImport = activeIdentity
    }

    /// Later is a local decision. Even a temporarily unavailable Keychain must
    /// not prevent continuing to the actual pairing or import step.
    func deferCloudRecovery(for device: UUID) {
        guard !isWorking, state.cloudRecoveryOffer == device, activeIdentity?.deviceID == device else { return }
        if !state.cloudSaveUnconfirmed {
            deferredRecoveryDevice = device
            try? coordinator?.vault.deferCloudRecovery(for: device)
        }
        state.deferCloudRecovery(for: device)
    }

    func pauseImport() { importing?.cancel() }

    func startImport() {
        guard !isWorking, offersImport, let owner = activeIdentity else { return }
        importProgress = .init()
        activity = .importing
        let token = generation
        importing = Task { [weak self] in
            guard let self else { return }
            do {
                let client = try PaeoniaConvexClientProvider.shared.client()
                let remaining = try await client.importEarlierData(for: owner) { [weak self] value in
                    guard let self, self.generation == token else { return }
                    self.importProgress = value
                }
                guard generation == token, activeIdentity == owner else { throw ContentProtectionError.revoked }
                incompleteImport = remaining > 0
            } catch {
                guard generation == token else { return }
                if !error.isCancellation { issue = PaeoniaFailure(error) == .offline ? .offline : .unavailable }
            }
            await finishImport(token: token)
        }
    }

    private func finishImport(token: UUID) async {
        guard generation == token else { return }
        importProgress = nil
        importing = nil
        activity = nil
        needsRefresh = false
        if Task.isCancelled {
            Task { [weak self] in await self?.perform(.refresh) }
        } else {
            await perform(.refresh)
        }
    }

    func open(
        user: UUID, prepareHistory: PrepareHistory? = nil,
        eligible: @escaping @MainActor () async -> OfflineMembership?
    ) async {
        if user != userID {
            if userID != nil { close() }
            userID = user
            hasSeenDirectory = false
        }
        eligibility = eligible
        self.prepareHistory = prepareHistory
        await perform(.refresh)
    }

    func observe(
        user: UUID, prepareHistory: @escaping PrepareHistory,
        eligible: @escaping @MainActor () async -> OfflineMembership?
    ) async {
        await open(user: user, prepareHistory: prepareHistory, eligible: eligible)
        guard userID == user, !Task.isCancelled else { return }
        let token = generation
        let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
        for await change in live.subscribe("encryption:directory_state", as: EncryptionDirectory.self) {
            guard !Task.isCancelled, userID == user, token == generation else { return }
            switch change {
            case .value(let directory):
                received(directory)
                guard directory.account.userID == user else { continue }
                await perform(.refresh)
            case .failure(let error):
                directoryFailed(error)
            }
        }
    }

    func directoryFailed(_ error: any Error) {
        needsConnection = true
        if LiveQueryService.isPermanentRefusal(error) { requireRefresh(because: .revoked) }
    }

    @discardableResult
    func perform(_ action: EncryptionAction, userInitiated: Bool = false) async -> EncryptionAccessIssue? {
        guard let userID else { return .unavailable }
        // An offline approval may describe a device that has since been removed.
        guard offlineMembership == nil || action.isRefresh else {
            issue = .offline
            return .offline
        }
        let token = generation
        let save = cloudSave
        if case .enableCloudRecovery(let device) = action {
            guard activeIdentity?.deviceID == device else { return .unavailable }
            let granted = await save.begin(behind: activity, lifetime: consentLifetime)
            guard generation == token else { return .unavailable }
            guard granted else { return present(.unavailable, for: action) }
        } else if isWorking {
            needsRefresh = needsRefresh || action.isRefresh
            return action.isRefresh ? nil : .unavailable
        }
        activity = EncryptionActivity(action, userInitiated: userInitiated)
        let result = await resolve(action, user: userID, token: token)
        save.finish(action)
        guard generation == token else { return .unavailable }
        await finishAction()
        return result
    }

    private func finishAction() async {
        // Reserve the turn before another directory event can win it.
        activity = cloudSave.resume() ? .savingKey : nil
        if needsRefresh, activity == nil {
            needsRefresh = false
            await perform(.refresh)
        }
    }

    private func submit(_ action: EncryptionAction, user: UUID) async throws -> EncryptionResolution {
        let control = try controller(user: user)
        guard case .enableCloudRecovery(let device) = action else { return try await control.resolve(action) }
        guard activeIdentity?.deviceID == device, offlineMembership == nil else {
            throw ContentProtectionError.staleRevision
        }
        return try await cloudSave.save(on: device, using: control)
    }

    private func resolve(_ action: EncryptionAction, user: UUID, token: UUID) async -> EncryptionAccessIssue? {
        let ticket = approvals.generation
        do {
            let result = try await submit(action, user: user)
            guard generation == token else { return .unavailable }
            try await prepareIfChanged(result, user: user, token: token)
            guard generation == token, approvals.generation == ticket else { return .unavailable }
            try await accept(result, user: user, ticket: ticket)
            guard generation == token else { return .unavailable }
            // An unrelated subscription event should not dismiss a typing error.
            if !action.isRefresh || issue != .wrongCode { issue = nil }
            return nil
        } catch {
            guard generation == token else { return .unavailable }
            let failure = handle(error, action: action)
            if action.isRefresh, PaeoniaFailure(error) == .offline {
                await readOfflineIfEligible(ticket: ticket)
            }
            return failure
        }
    }
}

extension EncryptionAccess {
    private func controller(user: UUID) throws -> EncryptionCoordinator {
        if let coordinator {
            guard coordinator.vault.user == user else { throw ContentProtectionError.wrongContext }
            return coordinator
        }
        try PartnerContact.protectLinkedName(owner: user)
        let keychain = try EncryptionKeychain(
            user: user, deployment: PaeoniaConvexClientProvider.deploymentURL(in: .main),
            installation: EncryptionKeychain.installationID()
        )
        let client = try PaeoniaConvexClientProvider.shared.client()
        let signIns = OtherDeviceSignIns.current()
        let token = generation
        let remote = EncryptionGateway(client: client) { [weak self] directory in
            guard self?.generation == token else { return }
            self?.received(directory)
        }
        let control = EncryptionCoordinator(
            vault: EncryptionVault(user: user, storage: keychain), remote: remote,
            endOtherSignIns: { try await signIns.endOthers() }
        )
        coordinator = control
        return control
    }

    private func received(_ directory: EncryptionDirectory) {
        if !hasSeenDirectory { try? approvals.removeSnapshot() }
        hasSeenDirectory = true
        guard directory.account.userID == userID else {
            lock()
            return
        }
        if encryption === PaeoniaEncryption.shared { directory.observeWidgets(identity: activeIdentity) }
        if let current = activeIdentity, directory.mustLock(current) {
            lock()
            if isWorking { needsRefresh = true }
        }
    }

    // A previous archive may have left local previews behind. Prepare this
    // scope before exposing a ready route or persisting an offline approval.
    private func prepareIfChanged(_ result: EncryptionResolution, user: UUID, token: UUID) async throws {
        guard let prepareHistory, result.state.phase == .ready, let next = result.session?.identity else { return }
        guard next.userID == user else { throw ContentProtectionError.wrongContext }
        guard activeIdentity != next || offlineMembership != nil ||
                result.state.ownImportRevision != state.ownImportRevision ||
                result.state.partnerImportRevision != state.partnerImportRevision ||
                result.state.historyAccess != state.historyAccess else { return }
        do {
            try await prepareHistory(next, result.state)
            try Task.checkCancellation()
        } catch {
            if generation == token { requireRefresh() }
            throw error
        }
    }

    private func accept(_ result: EncryptionResolution, user: UUID, ticket: UInt64) async throws {
        let checked = Date.now
        if let session = result.session {
            guard session.identity.userID == user else { throw ContentProtectionError.wrongContext }
            if result.state.phase == .ready, session.identity.coupleID != nil, result.state.earlierContent == nil {
                do {
                    try await approvals.save(result, checkedAt: checked, ifCurrent: ticket)
                } catch {
                    guard ticket == approvals.generation else { throw ContentProtectionError.revoked }
                    try? approvals.removeSnapshot()
                }
            } else {
                try? approvals.removeSnapshot()
            }
            try approvals.ifCurrent(ticket) {
                #if os(iOS)
                if encryption === PaeoniaEncryption.shared, let container = PaeoniaAppGroup.containerURL {
                    let waiting = switch result.state.phase {
                    case .verify, .awaitingConfirmation: true
                    default: false
                    }
                    try? WidgetProjectionApproval.install(session, waiting: waiting, in: container)
                }
                #endif
                encryption.install(session)
            }
            activated(session.identity)
        } else {
            lock()
        }
        hasSeenDirectory = true
        offlineMembership = nil
        var presentation = result.state
        presentation.deferCloudRecovery(for: deferredRecoveryDevice)
        deviceChange = .next(after: deviceChange, activity: activity, from: state, to: presentation)
        state = presentation
        needsConnection = false
        lastChecked = checked
    }

    private func readOfflineIfEligible(ticket: UInt64) async {
        guard !hasSeenDirectory, activeIdentity == nil, let eligibility, let coordinator,
              let member = await eligibility(), member.owner == userID,
              let cached = try? await approvals.read(vault: coordinator.vault, membership: member, ifCurrent: ticket),
              await eligibility() == member, member.owner == userID, !hasSeenDirectory, !Task.isCancelled
        else { return }
        do {
            try approvals.ifCurrent(ticket) { encryption.installOffline(cached.session) }
        } catch {
            return
        }
        activated(cached.session.identity)
        offlineMembership = member
        state = EncryptionAccessState(phase: .ready)
        lastChecked = cached.checkedAt
        needsConnection = true
        issue = nil
    }

    private func activated(_ identity: EncryptionIdentity) {
        guard activeIdentity != identity else { return }
        activeIdentity = identity
        #if os(iOS)
        if encryption === PaeoniaEncryption.shared {
            MediaCacheRotation.didInstall(identity, encryption: encryption)
        }
        #endif
    }

    func recheckMembership(_ current: OfflineMembership?) {
        guard let offlineMembership, offlineMembership != current else { return }
        lock()
        state.phase = .unavailable
    }

    private func lock() {
        cloudSave.cancel()
        importing?.cancel()
        state.rotationRecovery = nil
        deviceChange = nil
        activeIdentity = nil
        offlineMembership = nil
        hasSeenDirectory = true
        encryption.lock()
        try? approvals.invalidate()
    }

    private func present(_ failure: EncryptionAccessIssue, for action: EncryptionAction) -> EncryptionAccessIssue {
        // A directory update can lock the device while a save waits or reads.
        if case .enableCloudRecovery(let device) = action, activeIdentity?.deviceID != device {
            return issue ?? .unavailable
        }
        if failure == .cloudUnconfirmed { state.cloudSaveUnconfirmed = true }
        if !action.reportsFailureInline(in: state) { issue = failure }
        return failure
    }

    private func handle(_ error: any Error, action: EncryptionAction) -> EncryptionAccessIssue? {
        if error is CancellationError, !action.isCloudSave { return nil }
        if let result = action.recoverableIssue(error, in: state.phase) {
            if result == .offline || (!action.isCloudSave && error is URLError) {
                needsConnection = true
                if state.phase == .checking { state.phase = .unavailable }
            }
            return present(result, for: action)
        }
        if action.isRefresh {
            lock()
            state.phase = .unavailable
        }
        if case ContentProtectionError.revoked = error {
            issue = .revoked
        } else {
            if state.phase == .checking { state.phase = .unavailable }
            issue = .unavailable
        }
        return issue
    }
}
