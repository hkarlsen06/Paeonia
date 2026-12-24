import Foundation
import Observation

@Observable
final class PairingInviteViewModel {
    private(set) var invite: PairingInvite?
    private(set) var isLoading = false
    private(set) var isRevoking = false
    /// The newest problem. The view shows it in the banner and then clears it, except
    /// for `.createFailed`, which stays so the retry card can show.
    private(set) var error: PairingInviteFlowError? {
        didSet { errorFailure = .other }
    }
    /// Why the newest problem happened, so its copy blames the connection only when
    /// the phone is offline. A problem without a thrown error counts as `.other`.
    private(set) var errorFailure = PaeoniaFailure.other
    private(set) var didCopyCode = false

    let userID: String?
    /// This phone already had an invitation when the screen opened, so the person has seen it before.
    let isReturning: Bool
    private let pairingService: (any PairingServicing)?
    private let operationProvider: any SyncClientOperationProviding
    private let inviteStore: any PairingInviteStoring
    private let now: @MainActor () -> Date
    private var cachedInvite: PairingInvite?
    private var copyResetTask: Task<Void, Never>?

    init(
        userID: String?,
        pairingService: (any PairingServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        inviteStore: (any PairingInviteStoring)? = nil,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.userID = userID
        self.pairingService = pairingService ?? (try? RemotePairingService.live())
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        let inviteStore = inviteStore ?? UserDefaultsPairingInviteStore.shared
        self.inviteStore = inviteStore
        self.now = now

        let cachedInvite = userID.flatMap { inviteStore.loadInvite(for: $0) }
        self.cachedInvite = cachedInvite
        isReturning = cachedInvite != nil
    }

    var isPresentationReady: Bool {
        invite != nil || error == .createFailed
    }

    /// True while something is changing the invite, so buttons wait.
    var isBusy: Bool {
        isLoading || isRevoking
    }

    func loadInviteIfNeeded() async {
        guard invite == nil, !isLoading else {
            return
        }

        if let cachedInvite {
            await validateCachedInvite(cachedInvite)
            return
        }

        await createInvite()
    }

    func createInvite() async {
        guard !isLoading, !isRevoking else {
            return
        }

        guard let userID, let pairingService else {
            error = .createFailed
            return
        }

        isLoading = true
        error = nil

        do {
            let createdInvite = try await pairingService.createInvite(
                operation: operationProvider.makeOperation(),
                expiresAt: inviteExpiryDate()
            )
            invite = createdInvite
            inviteStore.saveInvite(createdInvite, for: userID)
        } catch {
            self.error = .createFailed
            errorFailure = PaeoniaFailure(error)
        }

        isLoading = false
    }

    /// Replaces the shown code. A failure keeps the current code on screen and reports
    /// `.replaceFailed`. Only when there is no code at all does it show the retry card.
    @discardableResult
    func revokeAndCreateNewInvite() async -> Bool {
        guard !isBusy else { return false }

        let existingInvite = invite
        isRevoking = true
        error = nil
        defer { isRevoking = false }

        guard let userID, let pairingService else {
            error = existingInvite == nil ? .createFailed : .replaceFailed
            return false
        }

        do {
            let createdInvite: PairingInvite
            if let existingInvite {
                createdInvite = try await pairingService.rotateInvite(
                    currentInvite: existingInvite,
                    operation: operationProvider.makeOperation(),
                    expiresAt: inviteExpiryDate()
                )
            } else {
                createdInvite = try await pairingService.createInvite(
                    operation: operationProvider.makeOperation(),
                    expiresAt: inviteExpiryDate()
                )
            }
            invite = createdInvite
            cachedInvite = nil
            inviteStore.saveInvite(createdInvite, for: userID)
            if let existingInvite, existingInvite.id != createdInvite.id {
                PrivatePairingInvites.retire(inviteID: existingInvite.id, ownerID: userID)
            }
            return true
        } catch {
            if existingInvite == nil {
                inviteStore.clearInvite(for: userID)
                self.error = .createFailed
            } else {
                self.error = .replaceFailed
            }
            errorFailure = PaeoniaFailure(error)
            return false
        }
    }

    /// Only an explicit request for a new code may invalidate a link shared on another device.
    func refreshPresentedInvite() async {
        guard let invite, !isBusy else { return }
        await validateCachedInvite(invite)
    }

    func clearError() {
        error = nil
    }

    /// Call after writing the code to the pasteboard. Shows "Copied" for a moment, and a
    /// second copy restarts that moment instead of ending early.
    func noteCodeCopied() {
        didCopyCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else {
                return
            }

            self?.didCopyCode = false
        }
    }

    // MARK: - Invite helpers

    private func inviteExpiryDate() -> Date {
        Calendar.current.date(byAdding: .day, value: PairingInviteCode.lifetimeDays, to: now())
            ?? now().addingTimeInterval(TimeInterval(PairingInviteCode.lifetimeDays) * 24 * 60 * 60)
    }

    private func validateCachedInvite(_ cachedInvite: PairingInvite) async {
        guard let userID, let pairingService else {
            error = .createFailed
            return
        }

        isLoading = true
        error = nil

        do {
            let validation = try await pairingService.validateInvite(cachedInvite)
            isLoading = false
            self.cachedInvite = nil
            // The partner joined while the inviter was away. Keep the existing
            // question or drawing open until access takes over the route.
            if validation.status == .accepted, invite?.id == cachedInvite.id { return }
            if validation.status == .pending, validation.inviteID == cachedInvite.id,
               let expiresAt = validation.expiresAt {
                let validatedInvite = PairingInvite(
                    id: cachedInvite.id, code: cachedInvite.code, joinURL: cachedInvite.joinURL, expiresAt: expiresAt
                )
                invite = validatedInvite
                inviteStore.saveInvite(validatedInvite, for: userID)
                return
            }

            if validation.status == .expired || validation.status == .revoked {
                PrivatePairingInvites.retire(inviteID: cachedInvite.id, ownerID: userID)
            }
            inviteStore.clearInvite(for: userID)
            // Keep the question presenter mounted with sharing disabled while
            // fetching the replacement. Don't offer a known invalid code on failure.
            await createInvite()
            if error != nil { invite = nil }
        } catch is CancellationError {
            isLoading = false
        } catch {
            // The check did not finish, which is not the same as the server saying the
            // code is dead. A code that has not expired is still the best one to show.
            if cachedInvite.expiresAt > now() {
                invite = cachedInvite
                self.cachedInvite = nil
            } else {
                invite = nil
                self.error = .createFailed
                errorFailure = PaeoniaFailure(error)
            }
            isLoading = false
        }
    }
}
