import Foundation

/// Takes what a pick gave, once it has loaded. False when what it was picked for is gone, and then
/// the files are gone too.
typealias MemoryMediaLanding = @MainActor (_ loaded: [MemoryDraftMedia]) -> Bool

/// Photos and videos picked for the new-memory draft. A video from iCloud can take minutes, and
/// meanwhile the person can close the form, delete the draft or start another one.
extension MemoriesViewModel {
    /// How many picks the open draft still waits for, whichever form they were made in.
    var loadingMediaCount: Int { loadingMedia[draft.id] ?? 0 }

    /// Call it when a pick starts, and the closure it returns when everything has loaded. What
    /// loaded joins the draft that was open when the pick started, also after its form was closed,
    /// and never another draft.
    func importMedia(_ count: Int) -> MemoryMediaLanding {
        let id = draft.id
        let userID = currentUserID
        loadingMedia[id, default: 0] += count
        return { [self] loaded in
            let left = (loadingMedia[id] ?? 0) - count
            loadingMedia[id] = left > 0 ? left : nil
            guard userID == currentUserID, holdsDraft(id) else {
                MemoryDraftMedia.deleteVideoFiles(of: loaded)
                return false
            }
            var next = draft
            next.media += loaded
            updateDraft(next)
            return true
        }
    }

    /// The tabs can have been built again since, and then another view model holds the saved draft.
    /// When that one has changed or deleted it, this one's copy is old and must not be saved.
    private func holdsDraft(_ id: UUID) -> Bool {
        guard let currentUserID, draft.id == id, draftFailure != .read else { return false }
        return draftStore.changeCount(.form, for: currentUserID) == savedDraftChange
    }

    /// Call after this model has read, saved or deleted the saved draft.
    func noteSavedDraft() {
        savedDraftChange = currentUserID.map { draftStore.changeCount(.form, for: $0) } ?? 0
    }
}
