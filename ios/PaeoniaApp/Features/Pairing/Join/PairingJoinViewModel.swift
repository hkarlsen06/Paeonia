import Foundation
import Observation

/// Checks a partner's code and joins it. The root owns one, so a code typed on the
/// paywall or the invite screen is checked once, and the join screen opens with the
/// inviter already known.
@Observable
final class PairingJoinViewModel {
    /// Who the checked code belongs to.
    private(set) var invitePreview: PairingInvitePreview?
    /// The normalized code `invitePreview` belongs to.
    private(set) var checkedCode: String?
    private var activeCheck: UUID?
    var isChecking: Bool { activeCheck != nil }
    private(set) var isAccepting = false
    /// This person asked to bring back what the two had, and the inviter has not answered yet.
    /// Either answer pairs them, and the root then leaves this screen.
    private(set) var isWaitingForPartner = false
    /// The newest problem. The caller decides whether it goes to the banner.
    private(set) var lastError: PairingJoinError?

    /// The user the preview was checked for. A different user checks again.
    private(set) var checkedUserID: String?
    /// The inviter's photo from the invitation card this person joined. It outlives the
    /// checked code, so the pairing celebration shows it while the partner's own photo loads.
    private var joinedInviterPhoto: (userID: UUID, data: Data)?
    /// An accept whose answer never arrived, so it may have paired the couple.
    /// Retrying the same code reuses its operation, and the server replays the
    /// stored result instead of failing because the couple now exists. The retry
    /// also skips the preview, which would now report the used invite as gone.
    private var unconfirmedAccept: UnconfirmedJoin?

    private let pairingService: (any PairingServicing)?
    private let operationProvider: any SyncClientOperationProviding
    typealias Stage = @MainActor (UUID, String, String, PairingInvitePreview) throws -> UUID
    private let stage: Stage
    private let retire: @MainActor (UUID, String) -> Void
    typealias OpenCard = @MainActor (UUID, PairingInvitePreview, String) -> PairingInviteCard?
    private let openCard: OpenCard

    init(
        pairingService: (any PairingServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        retire: @escaping @MainActor (UUID, String) -> Void = PrivatePairingInvites.retire,
        stage: @escaping Stage = PrivatePairingInvites.stage,
        openCard: @escaping OpenCard = PrivatePairingInvites.openPreview
    ) {
        self.pairingService = pairingService ?? (try? RemotePairingService.live())
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.retire = retire
        self.stage = stage
        self.openCard = openCard
    }

    var isBusy: Bool {
        isChecking || isAccepting
    }

    /// The preview for `code`, or nil while that code has not been checked.
    func preview(for code: String?) -> PairingInvitePreview? {
        guard let code, let checkedCode,
              (try? PairingInviteCode.normalized(code)) == checkedCode
        else {
            return nil
        }

        return invitePreview
    }

    /// An invite link can replace the code while the sharing alert is up. Consent
    /// applies only to the account and partner the person saw in that preview.
    struct DrawingConsent: Equatable {
        let code: String
        let reference: UUID?
        let ownerID: String?
        let inviteID: UUID
        let partnerID: UUID
        let partnerName: String?
        let restore: Bool
    }

    func drawingConsent(for code: String?, reference: UUID? = nil, restore: Bool) -> DrawingConsent? {
        guard let preview = preview(for: code), let checkedCode, !isBusy else { return nil }
        return DrawingConsent(
            code: checkedCode, reference: reference, ownerID: checkedUserID,
            inviteID: preview.inviteID, partnerID: preview.inviterUserID,
            partnerName: preview.inviterDisplayName?.trimmedNonEmpty, restore: restore
        )
    }

    /// The last check could not finish, and trying again may work.
    var checkFailure: PaeoniaFailure? {
        if case let .checkFailed(failure) = lastError {
            return failure
        }
        return nil
    }

    /// Looks up who a code belongs to without joining. A failed check keeps the
    /// earlier preview, so the join screen under the code sheet stays as it was.
    /// `reference` is the saved link or typed code, which opens the inviter's sealed name and photo.
    func checkCode(
        _ codeInput: String, currentUserID: String?, reference: UUID? = nil, replacingCheck: Bool = false
    ) async -> Bool {
        guard !isAccepting, !isChecking || replacingCheck else { return false }
        // Opening another link can replace a pending preview. An older reply
        // must leave the current partner and any error on screen alone.
        let request = UUID()
        activeCheck = request
        defer { if activeCheck == request { activeCheck = nil } }

        guard let code = try? PairingInviteCode.normalized(codeInput) else {
            return fail(.invalid)
        }

        lastError = nil
        if let known = knownPreview(for: code, userID: currentUserID) {
            return show(known, code: code, userID: currentUserID, hasCredential: reference != nil)
        }

        guard let pairingService else {
            return fail(.checkFailed(.other))
        }

        do {
            let preview = try await pairingService.previewInvite(codeInput: code)
            guard activeCheck == request, !Task.isCancelled else { return false }
            return show(
                preview.map { opened($0, reference: reference, code: code) },
                code: code, userID: currentUserID, hasCredential: reference != nil
            )
        } catch {
            guard activeCheck == request, !error.isCancellation else { return false }
            return fail(.checkFailed(PaeoniaFailure(error)))
        }
    }

    /// Consent belongs to the account and preview the person saw. Asking
    /// to restore an earlier relationship still waits for a separate answer.
    func acceptCheckedInvite(
        _ invite: PendingJoinInvite, ownerID: String, preview: PairingInvitePreview, restore: Bool = false
    ) async -> Bool {
        guard !isBusy, let pairingService, invite.refusal == nil, ownerID == checkedUserID,
              preview == self.preview(for: invite.code) else { return false }

        isAccepting = true
        lastError = nil
        defer { isAccepting = false }

        guard let attempt = joinAttempt(invite, ownerID: ownerID, restore: restore, preview: preview) else {
            return fail(.privateInvite)
        }
        // The live update that pairs the two can come before this request's answer.
        joinedInviterPhoto = preview.inviterPhotoData.map { (preview.inviterUserID, $0) }

        do {
            let result = try await pairingService.acceptInvite(
                codeInput: invite.code,
                operation: attempt.operation,
                startedOn: nil,
                restore: restore,
                privateInviteID: attempt.privateInviteID
            )
            unconfirmedAccept = nil
            isWaitingForPartner = result == .waitingForPartner
            return true
        } catch let error as PaeoniaConvexError {
            // The server answered, so nothing was saved and the next try starts
            // fresh. Only a lost answer leaves the outcome unknown.
            if case let .server(_, message) = error {
                unconfirmedAccept = nil
                if let id = attempt.privateInviteID { retire(id, ownerID) }
                if Self.inviteIsGone(message) {
                    clearCheckedCode()
                    return fail(.refused(.notFound))
                }
            } else {
                unconfirmedAccept = attempt
            }
            return fail(.joinFailed(PaeoniaFailure(error)))
        } catch is CancellationError {
            unconfirmedAccept = attempt
            return false
        } catch {
            unconfirmedAccept = attempt
            return fail(.joinFailed(PaeoniaFailure(error)))
        }
    }

    /// The join to send. It reuses the operation of an earlier join of the same code and
    /// choice whose answer never arrived, so the server replays that result.
    private func joinAttempt(
        _ invite: PendingJoinInvite, ownerID: String, restore: Bool, preview: PairingInvitePreview
    ) -> UnconfirmedJoin? {
        if let previous = unconfirmedAccept, previous.invite == invite, previous.userID == ownerID,
           previous.restore == restore, previous.preview == preview {
            return previous
        }
        // The live directory can arrive before the reply to this request.
        // Only the public ID of the approved invite may leave the phone.
        var privateInviteID: UUID?
        if preview.typedID != nil, invite.reference == nil, !preview.canRestore, !preview.restoreRequested {
            return nil
        }
        if !restore, !preview.canRestore, !preview.restoreRequested, let reference = invite.reference {
            guard let id = try? stage(reference, invite.code, ownerID, preview), id == preview.inviteID else {
                return nil
            }
            privateInviteID = id
        }
        return UnconfirmedJoin(
            invite: invite, userID: ownerID, restore: restore, preview: preview,
            operation: operationProvider.makeOperation(), privateInviteID: privateInviteID
        )
    }

    /// Forgets the checked code. An unconfirmed join is kept, so entering the same
    /// code again still replays it.
    func clearCheckedCode() {
        activeCheck = nil
        invitePreview = nil
        checkedCode = nil
        checkedUserID = nil
        lastError = nil
        isWaitingForPartner = false
    }

    func endSession() {
        clearCheckedCode()
        unconfirmedAccept = nil
        joinedInviterPhoto = nil
    }

    /// The photo on the invitation this person joined, when `partnerID` sent it.
    func invitationPhoto(of partnerID: UUID?) -> Data? {
        guard let partnerID, let joinedInviterPhoto, joinedInviterPhoto.userID == partnerID else {
            return nil
        }
        return joinedInviterPhoto.data
    }

    /// The server's answers for an invite that was used, ran out, was replaced, or
    /// can no longer be joined since the preview. Trying again cannot help.
    private static func inviteIsGone(_ message: String) -> Bool {
        [
            "pairing invite is not available",
            "pairing invite is not pending",
            "pairing invite is expired",
            "one of the users already has an active couple",
        ].contains { message.contains($0) }
    }

    /// A preview this user already has for `code`, from an earlier check or from a
    /// join whose answer never arrived.
    private func knownPreview(for code: String, userID: String?) -> PairingInvitePreview? {
        if checkedCode == code, checkedUserID == userID, let invitePreview {
            return invitePreview
        }

        if let unconfirmedAccept, unconfirmedAccept.invite.code == code, unconfirmedAccept.userID == userID {
            return unconfirmedAccept.preview
        }

        return nil
    }

    /// Adds the inviter's name and photo from the sealed card, when the saved link opens it.
    private func opened(_ preview: PairingInvitePreview, reference: UUID?, code: String) -> PairingInvitePreview {
        guard let reference, let card = openCard(reference, preview, code) else { return preview }
        var opened = preview
        opened.inviterDisplayName = card.name ?? preview.inviterDisplayName
        opened.inviterPhotoData = card.photo
        return opened
    }

    private func show(_ preview: PairingInvitePreview?, code: String, userID: String?, hasCredential: Bool) -> Bool {
        guard let preview else { return fail(.refused(.notFound)) }
        if let userID, AuthUserIdentity.matches(userID, preview.inviterUserID.uuidString) {
            return fail(.refused(.ownCode))
        }
        if preview.typedID != nil, !hasCredential {
            return fail(.refused(.missingGroup))
        }
        invitePreview = preview
        checkedCode = code
        checkedUserID = userID
        isWaitingForPartner = preview.restoreRequested
        return true
    }

    private func fail(_ error: PairingJoinError) -> Bool {
        lastError = error
        return false
    }
}

private struct UnconfirmedJoin {
    let invite: PendingJoinInvite
    let userID: String
    /// The server hashes the choice with the operation, so the other choice needs a new one.
    let restore: Bool
    let preview: PairingInvitePreview
    let operation: PairingClientOperation
    let privateInviteID: UUID?
}
