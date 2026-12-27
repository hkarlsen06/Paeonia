import Foundation

/// What waits in the camera's place on the phone (`MemoryDraftSlot.camera`), beside what
/// `cameraDraft` holds. Only `current` may be written over or cleared with `cameraDraft`.
enum CameraCopy {
    /// Nobody has looked yet, so an earlier photo can wait there.
    case unread
    /// The copy of `cameraDraft`, or nothing.
    case current
    /// An earlier photo that the new-memory draft took in. The draft isn't saved yet, so this is
    /// the only saved copy.
    case inDraft
    /// An earlier photo that could not be opened, with what could be.
    case unreadable(MemoryDraft?)

    var isUnreadable: Bool {
        if case .unreadable = self { true } else { false }
    }
}

/// A photo taken with the camera button becomes a memory of its own. It is saved on the phone
/// from the moment it is taken, beside the new-memory draft and never over it.
extension MemoriesViewModel {
    /// Whether the next photo gets a saved copy of its own. The camera opens only then.
    var isCameraFree: Bool {
        if draftFailure != .read, case .current = cameraCopy { true } else { false }
    }

    /// An earlier photo joins the new-memory draft first, so it is never replaced.
    func startCameraDraft(photo: Data) {
        keepCameraDraft()
        restoreCameraDraft()
        flushDraft()
        cameraDraft.add(MemoryDraft(media: MemoryDraftMedia.photos([photo]), isDateChosen: true))
        saveCameraDraftNow()
    }

    /// Typing saves after a short pause, like the new-memory form.
    func updateCameraDraft(_ newDraft: MemoryDraft) {
        // The photo went with a breakup or a sign-out, also while its form is still open.
        guard newDraft != cameraDraft, !forgetEndedDrafts() else { return }
        cameraDraft = newDraft
        cameraDraftNeedsSaving = true
        scheduleDraftSave()
    }

    func saveCameraDraftNow() {
        guard let currentUserID, !forgetEndedDrafts() else { return }
        // An earlier photo has its only copy there. This one is saved once that one has joined the
        // draft, which `flushDraft` tries first.
        guard isCameraFree else {
            cameraDraftNeedsSaving = true
            notice = .draftSaveFailed
            return
        }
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
        guard let currentUserID, case .current = cameraCopy else { return }
        draftStore.clearDraft(.camera, for: currentUserID)
    }

    /// Moves the photo into the new-memory draft once its own form is closed. What the draft held
    /// stays. The camera's saved copy goes once the draft is saved, so a failure loses nothing.
    func keepCameraDraft() {
        forgetEndedDrafts()
        guard !cameraDraft.isEmpty, draftFailure != .read else { return }
        let kept = cameraDraft
        cameraDraft = MemoryDraft()
        cameraDraftNeedsSaving = false
        if case .current = cameraCopy { cameraCopy = .inDraft }
        addToDraft(kept)
    }

    /// The draft that took the photo in is saved or thrown away.
    func clearJoinedCameraCopy() {
        guard case .inDraft = cameraCopy, let currentUserID else { return }
        cameraCopy = .current
        draftStore.clearDraft(.camera, for: currentUserID)
    }

    /// Paeonia closed while the photo's form was open, so its photo waits in the draft. One that
    /// can't be opened, such as while the phone is locked, stays saved until the next try, until
    /// the person keeps what could be opened or until they delete it.
    func restoreCameraDraft() {
        switch cameraCopy {
        case .current: return
        // Reopening the form after a failed write retries the save. The photo and
        // its words are already in memory, with the camera copy still safe on disk.
        case .inDraft: return saveDraftNow()
        case .unread, .unreadable: break
        }
        // The photo can't join a draft that can't be read.
        guard let currentUserID, draftFailure != .read else { return }
        do {
            guard let waiting = try draftStore.draft(.camera, for: currentUserID) else {
                cameraCopy = .current
                return
            }
            cameraCopy = .inDraft
            addToDraft(waiting)
        } catch {
            let readable = (error as? IncompleteMemoryDraft)?.readable
            cameraCopy = .unreadable(readable.flatMap { $0.isEmpty ? nil : $0 })
            logFailure("Restoring a photo from the camera failed", error)
        }
    }

    /// The person keeps what could be opened of the waiting photo and its words.
    func recoverCameraCopy() {
        guard case let .unreadable(readable?) = cameraCopy else { return }
        cameraCopy = .inDraft
        addToDraft(readable)
    }

    /// The person deletes a waiting photo that can't be opened.
    func discardCameraCopy() {
        guard cameraCopy.isUnreadable, let currentUserID else { return }
        cameraCopy = .current
        draftStore.clearDraft(.camera, for: currentUserID)
    }

    private func addToDraft(_ kept: MemoryDraft) {
        draft.add(kept)
        draftNeedsSaving = true
        saveDraftNow()
    }
}
