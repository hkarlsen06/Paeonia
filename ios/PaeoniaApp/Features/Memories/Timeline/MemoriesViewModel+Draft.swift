import Foundation

extension MemoriesViewModel {
    /// Replaces the new-memory form contents and saves them for the signed-in user. An
    /// empty draft removes the saved one, which is how Cancel discards a draft.
    ///
    /// Typing saves after a short pause, because each save rewrites the stored draft.
    /// Adding or removing a photo or video, and emptying the draft, save right away.
    func updateDraft(_ newDraft: MemoryDraft) {
        // Words and photos from before a breakup or a sign-out went with it, also while their form
        // is still open.
        let isFromBefore = !draft.isEmpty
        if forgetEndedDrafts(), isFromBefore { return }
        guard draftFailure != .read, newDraft != draft else { return }
        let changesMediaOrEmpties = newDraft.media != draft.media || newDraft.isEmpty
        draft = newDraft
        draftNeedsSaving = true
        if changesMediaOrEmpties {
            saveDraftNow()
        } else {
            scheduleDraftSave()
        }
    }

    /// Siri brought photos from another app for a new memory. They join the new-memory draft,
    /// which keeps whatever the person had started, and the Memories screen opens the form.
    /// Before the tab has loaded `userID`'s draft, the photos go into the stored draft, which
    /// the tab then loads.
    func startNewMemory(adding photos: [Data], for userID: UUID?) {
        guard let userID else { return }
        forgetEndedDrafts()
        let added = MemoryDraftMedia.photos(photos)
        if currentUserID == userID, draftFailure == .read {
            pendingImportedPhotos[userID, default: []] += added
        } else if currentUserID == userID {
            var next = draft
            // The day a new draft falls on when its photos don't say.
            if next.isEmpty { next = MemoryDraft(id: next.id) }
            next.media += added
            updateDraft(next)
        } else {
            do {
                var stored = try draftStore.draft(for: userID) ?? MemoryDraft()
                stored.media += added
                try draftStore.setDraft(stored, for: userID)
            } catch {
                // Keep the incoming images in this model and surface the failure.
                // Configuration for this user must not replace them with an older draft.
                pendingImportedPhotos[userID, default: []] += added
                notice = .draftSaveFailed
            }
        }
        isNewMemoryRequested = true
    }

    /// Saves typed text that is still waiting for its delayed save. Call when the form
    /// closes or the app leaves the foreground.
    func flushDraft() {
        if draftNeedsSaving { saveDraftNow() }
        if cameraDraftNeedsSaving { saveCameraDraftNow() }
    }

    func restoreDraft() {
        resetDrafts()
        guard let currentUserID else { return }
        do {
            draft = try draftStore.draft(for: currentUserID) ?? MemoryDraft()
            noteSavedDraft()
            if let imported = pendingImportedPhotos.removeValue(forKey: currentUserID) {
                draft.media += imported
                draftNeedsSaving = true
                saveDraftNow()
            }
            restoreCameraDraft()
        } catch {
            if let partial = error as? IncompleteMemoryDraft, !partial.readable.isEmpty {
                recoverableDraft = partial.readable
            }
            draftFailure = .read
            logFailure("Restoring a memory draft failed", error)
        }
    }

    func recoverDraft() {
        guard draftFailure == .read, let currentUserID, var recovered = recoverableDraft else { return }
        recovered.media += pendingImportedPhotos.removeValue(forKey: currentUserID) ?? []
        recoverableDraft = nil
        draftFailure = nil
        draft = recovered
        saveDraftNow()
        restoreCameraDraft()
    }

    func discardDraft() {
        guard let currentUserID else { return }
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        draftStore.clearDraft(.form, for: currentUserID)
        noteSavedDraft()
        clearJoinedCameraCopy()
        MemoryDraftMedia.deleteVideoFiles(of: recoverableDraft?.media ?? draft.media)
        recoverableDraft = nil
        draft = MemoryDraft()
        draftFailure = nil
        draftNeedsSaving = false
        pendingImportedPhotos[currentUserID] = nil
    }

    func scheduleDraftSave() {
        pendingDraftSave?.cancel()
        pendingDraftSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushDraft()
        }
    }

    func saveDraftNow() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        guard let currentUserID, !forgetEndedDrafts() else { return }
        guard draftFailure != .read else { return }
        do {
            try draftStore.setDraft(draft, for: currentUserID)
            noteSavedDraft()
            draftNeedsSaving = false
            draftFailure = nil
            clearJoinedCameraCopy()
        } catch {
            draftNeedsSaving = true
            draftFailure = .write
            notice = .draftSaveFailed
            logFailure("Saving a memory draft failed", error)
        }
    }
}

extension MemoriesViewModel {
    func addMedia(
        _ edit: MemoryEdit, _ latest: MemoryRecord, _ permission: MemorySavePermission
    ) async -> StepResult {
        guard !edit.newMedia.isEmpty else { return .unchanged }
        guard let prepared = await prepare(
            edit.newMedia,
            coupleID: latest.snapshot.coupleID,
            startingSortOrder: (latest.snapshot.media.map(\.sortOrder).max() ?? 0) + 1,
            permission: permission
        ) else { return .failed }
        // A retry after the attach was queued finds its photos on the memory already.
        let visibleIDs = Set(latest.snapshot.media.filter(\.isVisible).map(\.memoryMediaID))
        let remaining = prepared.snapshots.filter { !visibleIDs.contains($0.memoryMediaID) }
        guard !remaining.isEmpty else {
            mediaPreparation.reset()
            return .unchanged
        }
        // The queued attach uploads them, and deletes the videos' files once they are sent.
        let attached = await perform(
            "Attaching photos to a memory failed", notice: .photoUploadFailed, memoryID: latest.snapshot.memoryID
        ) {
            _ = try await self.memoryService.attachMemoryMedia(
                ownerUserID: permission.userID,
                memoryID: latest.snapshot.memoryID,
                optimisticMedia: remaining,
                uploads: prepared.uploads.filter { !visibleIDs.contains($0.memoryMediaID) },
                callID: nil,
                operation: self.operationProvider.makeOperation(),
                privacyToken: permission.token
            )
        }
        guard attached else { return .failed }
        mediaPreparation.reset()
        return .saved
    }
}
