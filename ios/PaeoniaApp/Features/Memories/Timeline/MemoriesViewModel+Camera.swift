import Foundation

/// A photo taken with the camera button becomes a memory of its own. It is saved on the phone
/// from the moment it is taken, beside the new-memory draft and never over it.
extension MemoriesViewModel {
    func startCameraDraft(photo: Data) {
        restoreCameraDraft()
        flushDraft()
        cameraCopyIsInDraft = false
        cameraDraft = MemoryDraft(media: MemoryDraftMedia.photos([photo]), isDateChosen: true)
        saveCameraDraftNow()
    }

    /// Typing saves after a short pause, like the new-memory form.
    func updateCameraDraft(_ newDraft: MemoryDraft) {
        guard newDraft != cameraDraft else { return }
        cameraDraft = newDraft
        cameraDraftNeedsSaving = true
        scheduleDraftSave()
    }

    func saveCameraDraftNow() {
        guard let currentUserID else { return }
        do {
            try draftStore.setDraft(cameraDraft, .camera, for: currentUserID)
            cameraDraftNeedsSaving = false
        } catch {
            cameraDraftNeedsSaving = true
            notice = .draftSaveFailed
            logFailure("Saving a photo from the camera failed", error)
        }
    }

    /// The memory made from this draft is saved.
    func emptyDraft(in slot: MemoryDraftSlot) {
        switch slot {
        case .form: updateDraft(MemoryDraft())
        case .camera: discardCameraDraft()
        }
    }

    func discardCameraDraft() {
        cameraDraft = MemoryDraft()
        cameraDraftNeedsSaving = false
        guard let currentUserID else { return }
        draftStore.clearDraft(.camera, for: currentUserID)
    }

    /// Moves the photo into the new-memory draft once its own form is closed. What the draft held
    /// stays. The camera's saved copy goes once the draft is saved, so a failure loses nothing.
    func keepCameraDraft() {
        guard !cameraDraft.isEmpty, draftFailure != .read else { return }
        draft.add(cameraDraft)
        cameraDraft = MemoryDraft()
        cameraDraftNeedsSaving = false
        cameraCopyIsInDraft = true
        draftNeedsSaving = true
        saveDraftNow()
    }

    /// The draft that took the photo in is saved or thrown away.
    func clearJoinedCameraCopy() {
        guard cameraCopyIsInDraft, let currentUserID else { return }
        cameraCopyIsInDraft = false
        draftStore.clearDraft(.camera, for: currentUserID)
    }

    /// Paeonia closed while the photo's form was open, so its photo waits in the draft. One that
    /// can't be read yet, such as while the phone is locked, stays saved until the next try.
    func restoreCameraDraft() {
        guard let currentUserID, cameraDraft.isEmpty else { return }
        // Reopening the form after a failed write retries the save. The photo and
        // its words are already in memory, with the camera copy still safe on disk.
        if cameraCopyIsInDraft {
            saveDraftNow()
            return
        }
        do {
            guard let waiting = try draftStore.draft(.camera, for: currentUserID) else { return }
            cameraDraft = waiting
            keepCameraDraft()
        } catch {
            logFailure("Restoring a photo from the camera failed", error)
        }
    }
}
