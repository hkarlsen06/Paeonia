import SwiftUI

/// The first step: photos and videos from the library or the camera, or none.
struct NewMemoryPicturesStep: View {
    @Binding var draft: MemoryDraft
    let loadingCount: Int
    let importMedia: (_ count: Int) -> MemoryMediaLanding
    let retryDraft: (() -> Void)?
    let onNext: () -> Void

    private var hasPhotos: Bool {
        !draft.media.isEmpty || loadingCount > 0
    }

    var body: some View {
        NewMemoryPage(title: .memoriesNewPicturesTitle, retryDraft: retryDraft) {
            MemoryEditorPhotosField(
                arrangement: .grid,
                media: $draft.media,
                existingDescriptions: .constant([:]),
                removedExistingMediaIDs: .constant([]),
                loadingCount: loadingCount,
                importMedia: importMedia,
                existingMedia: [],
                currentUserID: nil,
                allowsPhotos: true,
                isSaving: false
            )
        } bar: {
            Button {
                // The next step needs to know whether there are photos, so it waits for them.
                if loadingCount == 0 { onNext() }
            } label: {
                Text(hasPhotos ? .memoriesNewNext : .memoriesNewPicturesSkip)
                    .modifier(PaeoniaButtonLoadingModifier(
                        isLoading: loadingCount > 0, spinnerColor: .paeoniaTextInverse
                    ))
            }
            .buttonStyle(PaeoniaProminenceButtonStyle(isProminent: hasPhotos))
            .disabled(draft.media.contains { PhotoDescription.isTooLong($0.accessibilityText) })
            .accessibilityIdentifier("memories.editor.next")
        }
    }
}
