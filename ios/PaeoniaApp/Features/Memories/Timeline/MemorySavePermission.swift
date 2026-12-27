import Foundation

/// The right to save something the person made, for the couple they made it in. Take it at the
/// shutter or when they tap Save, and let it go along to the last write. A breakup, a sign-out or
/// another couple in between ends it. The end of a call and a lapsed subscription don't.
struct MemorySavePermission {
    let userID: UUID
    let coupleID: UUID
    /// The last write takes it too, so it can't land once a purge has begun.
    let token: LocalPrivacyWriteGuard.Token
}

extension MemoriesViewModel {
    func savePermission() -> MemorySavePermission? {
        guard let currentUserID, let coupleID else { return nil }
        return MemorySavePermission(
            userID: currentUserID, coupleID: coupleID,
            token: LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: currentUserID)
        )
    }

    /// Ask again after every wait.
    func allows(_ permission: MemorySavePermission) -> Bool {
        permission.userID == currentUserID && permission.coupleID == coupleID
            && LocalPrivacyWriteGuard.shared.isCurrent(permission.token)
    }

    /// Gets the photos and videos of a form's save ready. Nil when one can't be read, which the
    /// person is told, and when the permission ended meanwhile.
    func prepare(
        _ media: [MemoryDraftMedia], coupleID: UUID, startingSortOrder: Int, permission: MemorySavePermission
    ) async -> MemoryMediaPreparation.Prepared? {
        let prepared = await mediaPreparation.prepare(
            media, coupleID: coupleID, ownerUserID: permission.userID, startingSortOrder: startingSortOrder,
            token: permission.token
        )
        guard allows(permission) else {
            forgetEndedDrafts()
            return nil
        }
        if prepared == nil { notice = .photoUploadFailed }
        return prepared
    }

    /// Empties everything about the drafts that is in memory, and starts over with the right to save.
    func resetDrafts() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        draft = MemoryDraft()
        recoverableDraft = nil
        draftNeedsSaving = false
        draftFailure = nil
        cameraDraft = MemoryDraft()
        cameraDraftNeedsSaving = false
        cameraCopy = .unread
        draftToken = currentUserID.map { LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: $0) }
        noteSavedDraft()
    }

    /// A breakup or a sign-out deletes the saved drafts. What is still in memory of them goes too,
    /// so a late save or a form that closes with the screen can't put it back on the phone.
    /// Returns whether that had happened.
    @discardableResult
    func forgetEndedDrafts() -> Bool {
        guard let draftToken, !LocalPrivacyWriteGuard.shared.isCurrent(draftToken) else { return false }
        if let currentUserID { pendingImportedPhotos[currentUserID] = nil }
        resetDrafts()
        return true
    }
}
