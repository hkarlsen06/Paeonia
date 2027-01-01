import Foundation
import Observation

/// Owns the live device subscription separately from feature feeds. A user who
/// cannot open their account yet must still be able to recover it.
@MainActor
@Observable
final class EncryptionAccess {
    static let shared = EncryptionAccess(retryDelays: EncryptionCheckRetry.delays)

    private(set) var state = EncryptionAccessState()
    private(set) var issue: EncryptionAccessIssue?
    private(set) var activity: EncryptionActivity?
    private(set) var deviceChange: EncryptionDeviceChange?
    private(set) var lastChecked: Date?
    private(set) var needsConnection = false
    private(set) var userID: UUID?
    private(set) var activeIdentity: EncryptionIdentity?
    private(set) var offlineMembership: OfflineMembership?
    private var deferredRecoveryDevice: UUID?
    @ObservationIgnored private var coordinator: EncryptionCoordinator?
    @ObservationIgnored private(set) var generation = UUID()
    @ObservationIgnored private var cloudSave = EncryptionCloudSave()
    private let consentLifetime: Duration
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var eligibility: (@MainActor () async -> OfflineMembership?)?
    typealias PrepareHistory = @MainActor (EncryptionIdentity, EncryptionAccessState) async throws -> Void
    @ObservationIgnored private var prepareHistory: PrepareHistory?
    @ObservationIgnored private var hasSeenDirectory = false
    /// The `lastChecked` the last reopen started from. A reopen that never reaches the server
    /// leaves `lastChecked` unchanged, so the idle gate waits instead of retrying in a loop.
    /// The directory feed, returning to the app and Try again still check meanwhile.
    @ObservationIgnored private var reopenedAfter: Date??
    let encryption: PaeoniaEncryption
    private let approvals: OfflineApprovalStore
    @ObservationIgnored private let retry: EncryptionCheckRetry
    private let network: NetworkReconnectSignal

    init(
        encryption: PaeoniaEncryption = .shared,
        approvals: OfflineApprovalStore = .shared,
        coordinator: EncryptionCoordinator? = nil,
        consentLifetime: Duration = .seconds(30),
        retryDelays: [Duration] = [], network: NetworkReconnectSignal = .shared
    ) {
        self.encryption = encryption
        self.approvals = approvals
        self.coordinator = coordinator
        self.consentLifetime = consentLifetime
        retry = EncryptionCheckRetry(delays: retryDelays)
        self.network = network
    }

    func clearIssue() { issue = nil }

    func recordMismatch(_ scope: EncryptionAccessState.VerificationScope) -> Bool {
        guard !isWorking, let coordinator, state.verificationScope == scope else { return false }
        do {
            try coordinator.requireManualCheck(scope)
        } catch {
            issue = .unavailable
            return false
        }
        state.endAutomaticCheck()
        return true
    }

    var savingKey: Bool { cloudSave.pending }

    func cancelCloudSave() { cloudSave.cancel() }

    func requireRefresh(because reason: EncryptionAccessIssue = .unavailable) {
        lock()
        state.phase = .unavailable
        issue = reason
    }

    func close() {
        lastChecked = nil
        reopenedAfter = nil
        needsConnection = false
        retry.reset()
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

    /// Later is a local decision. Even a temporarily unavailable Keychain must
    /// not prevent continuing to the actual pairing step.
    func deferCloudRecovery(for device: UUID) {
        guard !isWorking, state.cloudRecoveryOffer == device, activeIdentity?.deviceID == device else { return }
        if !state.cloudSaveUnconfirmed {
            deferredRecoveryDevice = device
            try? coordinator?.vault.deferCloudRecovery(for: device)
        }
        state.deferCloudRecovery(for: device)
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
        await openSaved(user: user)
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
        // Another check may have started. It ends the wait itself.
        if !isWorking { encryption.stopConfirming() }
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
        let keys = encryption.accessGeneration
        // A failed history step locks on its own. That lock must not restart the check.
        var preparing = false
        do {
            let result = try await submit(action, user: user)
            guard generation == token else { return .unavailable }
            preparing = true
            try await prepareIfChanged(result, user: user, token: token)
            preparing = false
            guard generation == token, approvals.generation == ticket else {
                return checkAgain(after: action, token: token)
            }
            try await accept(result, user: user, ticket: ticket)
            guard generation == token else { return .unavailable }
            // An unrelated subscription event should not dismiss a typing error.
            if !action.isRefresh || issue != .wrongCode { issue = nil }
            return nil
        } catch {
            guard generation == token else { return .unavailable }
            if !preparing, action.isRefresh, approvals.generation != ticket || droppedByLock(error, since: keys) {
                return checkAgain(after: action, token: token)
            }
            return await failed(action, error, ticket: ticket, token: token)
        }
    }

    private func failed(
        _ action: EncryptionAction, _ error: any Error, ticket: UInt64, token: UUID
    ) async -> EncryptionAccessIssue? {
        let failure = handle(error, action: action)
        guard action.isRefresh else { return failure }
        // The saved content is already open. The notice over it says there is no connection.
        if offlineMembership != nil, encryption.isConfirming { issue = nil }
        if PaeoniaFailure(error) == .offline {
            await readOfflineIfEligible(ticket: ticket)
        }
        if needsConnection {
            retry.schedule { [weak self] in
                guard let self, generation == token, needsConnection else { return }
                await perform(.refresh)
            }
        }
        return failure
    }
}

extension EncryptionAccess {
    private func controller(user: UUID) throws -> EncryptionCoordinator {
        if let coordinator {
            guard coordinator.vault.user == user else { throw ContentProtectionError.wrongContext }
            return coordinator
        }
        let token = generation
        let control = try EncryptionCoordinator.live(user: user) { [weak self] directory in
            guard self?.generation == token else { return }
            self?.received(directory)
        }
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
            if result.state.phase == .ready, session.identity.coupleID != nil {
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
        lastChecked = checked
        reachedServer()
    }

    private func reachedServer() {
        if needsConnection { network.notifyKeysApproved() }
        needsConnection = false
        retry.reset()
    }

    /// A privacy purge or a directory event locked the keys while a check ran, and the
    /// client drops every reply that overlaps a lock as revoked. That decides nothing
    /// about this device, and the lock already hid content, so check again.
    private func checkAgain(after action: EncryptionAction, token: UUID) -> EncryptionAccessIssue? {
        guard action.isRefresh, generation == token else { return .unavailable }
        needsRefresh = true
        return nil
    }

    /// A relationship purge locks the keys twice. Only the first lock also clears the
    /// offline approval, so the key generation is what shows the client dropped this reply.
    private func droppedByLock(_ error: any Error, since keys: UInt64) -> Bool {
        guard case ContentProtectionError.revoked = error else { return false }
        return encryption.accessGeneration != keys
    }

    /// A privacy purge can lock the keys after a check opened them, which hides content
    /// while the check still reads ready. Check again. Open keys make this do nothing,
    /// so the gate can call it each time a check ends.
    func reopenIfLocked() async {
        guard userID != nil, !isWorking, state.phase == .ready, offlineMembership == nil,
              let identity = activeIdentity, (try? encryption.requireOnlineIdentity()) != identity,
              reopenedAfter != .some(lastChecked) else { return }
        reopenedAfter = .some(lastChecked)
        await perform(.refresh)
    }

    /// Opens what this phone saved before the first check asks the server, so a slow connection
    /// never holds the launch. The keys only read until the check approves them, and a device that
    /// was removed locks as soon as the server says so.
    private func openSaved(user: UUID) async {
        guard !isWorking, !hasSeenDirectory, activeIdentity == nil, (try? controller(user: user)) != nil else { return }
        let token = generation
        // Holds back a check from another caller, because opening the keys would drop its reply.
        activity = .observing
        await readOfflineIfEligible(ticket: approvals.generation, confirming: true)
        guard generation == token else { return }
        activity = nil
        needsRefresh = false
        guard offlineMembership != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: EncryptionGateContent.checkLimit)
            guard let self, generation == token, offlineMembership != nil, encryption.isConfirming else { return }
            needsConnection = true
            encryption.stopConfirming()
        }
    }

    private func readOfflineIfEligible(ticket: UInt64, confirming: Bool = false) async {
        guard !hasSeenDirectory, activeIdentity == nil, let eligibility, let coordinator,
              let member = await eligibility(), member.owner == userID,
              let cached = try? await approvals.read(vault: coordinator.vault, membership: member, ifCurrent: ticket),
              await eligibility() == member, member.owner == userID, !hasSeenDirectory, !Task.isCancelled
        else { return }
        do {
            try approvals.ifCurrent(ticket) { encryption.installOffline(cached.session, confirming: confirming) }
        } catch {
            return
        }
        activated(cached.session.identity)
        offlineMembership = member
        state = EncryptionAccessState(phase: .ready)
        lastChecked = cached.checkedAt
        needsConnection = !confirming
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
            if result == .offline || (!action.isCloudSave && EncryptionAction.missedTheServer(error)) {
                needsConnection = true
                if state.phase == .checking { state.phase = .unavailable }
            }
            return present(result, for: action)
        }
        if action.isRefresh {
            lock()
            state.phase = .unavailable
            // The server answered, or this phone failed by itself. Neither waits for a connection.
            needsConnection = false
            retry.reset()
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
