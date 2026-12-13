import SwiftUI

/// The new-memory form on the view model's draft, for the Memories tab and the Us tab's visit
/// photo card. Present it in a sheet that calls `flushDraft()` when it closes. Swipe dismissal
/// waits for draft persistence, and a failed write keeps the form open with its attachments and
/// a retry action.
struct NewMemoryEditor: View {
    let viewModel: MemoriesViewModel
    var visitID: UUID?
    /// Called with the memory's id once it is saved, before the form closes.
    var onSaved: ((UUID) -> Void)?
    /// The saved draft, shown while the sheet closes. `createMemory` empties the view model's draft
    /// as soon as the memory is saved, so a kept draft can never save the same memory twice.
    @State private var saving: MemoryDraft?

    var body: some View {
        MemoryEditorView(
            draft: Binding(get: { saving ?? viewModel.draft }, set: { viewModel.updateDraft($0) }),
            allowsPhotos: viewModel.canAttachPhotos,
            knownPlaces: viewModel.knownPlaces,
            draftFailure: viewModel.draftFailure,
            draftNeedsSaving: viewModel.draftNeedsSaving,
            onRecoverDraft: viewModel.recoverableDraft == nil ? nil : { viewModel.recoverDraft() },
            onRetryDraft: {
                if viewModel.draftFailure == .read {
                    viewModel.restoreDraft()
                } else {
                    viewModel.saveDraftNow()
                }
            },
            onKeepDraft: { viewModel.saveDraftNow() },
            onDiscardDraft: { viewModel.discardDraft() }
        ) { title, date, note, media, _, place in
            saving = viewModel.draft
            let memoryID = UUID()
            let saved = await viewModel.createMemory(
                memoryID: memoryID, title: title, date: date, note: note, media: media, place: place,
                visitID: viewModel.draft.visitLink(forCardOf: visitID)
            )
            guard saved else {
                saving = nil
                return .failed
            }
            onSaved?(memoryID)
            return .saved
        }
    }
}
