import CoreLocation
import SwiftUI

/// A new memory in three steps: photos, words, and the day with a place. The Memories tab and
/// the Us tab's visit photo card open it. Present it in a sheet that calls `flushDraft()` when it
/// closes.
///
/// Everything goes into the view model's `MemoryDraft` as the person makes it, so a step back, a
/// swipe down or a closed app loses nothing. Swipe dismissal waits for the draft to be saved, and
/// a failed write keeps the form open with its attachments and a retry action. Photos and videos
/// are uploaded only when the memory is saved.
struct NewMemoryEditor: View {
    let viewModel: MemoriesViewModel
    let visitID: UUID?
    /// Whether a photo from the camera button that can't be opened comes before the form.
    let offersCameraCopy: Bool
    /// Called with the memory's id once it is saved, before the form closes. Returns whether the memory's
    /// screen opened under the form, which lets the memory's moment play (`MemoryMoment`).
    let onSaved: ((UUID) -> Bool)?
    /// Fixed while the form is open, so the step the person is on never changes under them.
    @State private var steps: [NewMemoryStep]
    /// The steps after the first, down to the one on screen.
    @State private var path: [NewMemoryStep]
    /// The saved draft, shown while the sheet closes. `createMemory` empties the view model's draft
    /// as soon as the memory is saved, so a kept draft can never save the same memory twice.
    @State private var saving: MemoryDraft?
    /// From Save until the form is gone, so nothing on it comes back before it closes. Off again after a failed save.
    @State private var isSaving = false
    @State private var hasSaved = false
    /// The memory's first pictures, for its moment. Nil until they are ready.
    @State private var momentPhotos: [UIImage]?
    @State private var isConfirmingDiscard = false
    @State private var isConfirmingDraftCancel = false
    /// The day the photos gave the draft, to take back when those photos are removed.
    @State private var photoDay: String?
    @State private var photoSpots: [CLLocationCoordinate2D] = []
    @State private var photoPlaces: [MemoryPlace] = []

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// A draft with words opens on them, with the photos one step back. `opensAt` is for
    /// developer scenarios.
    init(
        viewModel: MemoriesViewModel,
        visitID: UUID? = nil,
        offersCameraCopy: Bool = false,
        opensAt: NewMemoryStep? = nil,
        onSaved: ((UUID) -> Bool)? = nil
    ) {
        self.viewModel = viewModel
        self.visitID = visitID
        self.offersCameraCopy = offersCameraCopy
        self.onSaved = onSaved
        let steps: [NewMemoryStep] = viewModel.canAttachPhotos
            ? [.pictures, .words, .dayAndPlace] : [.words, .dayAndPlace]
        let choosesFirst = offersCameraCopy && viewModel.cameraCopy.isUnreadable
        let step = opensAt ?? (viewModel.draft.hasWords && !choosesFirst ? .words : steps[0])
        _steps = State(initialValue: steps)
        _path = State(initialValue: steps.firstIndex(of: step).map { Array(steps[0...$0].dropFirst()) } ?? [])
    }

    private var draft: Binding<MemoryDraft> {
        Binding(get: { saving ?? viewModel.draft }, set: { viewModel.updateDraft($0) })
    }

    /// Something saved can't be opened, and the person chooses what happens to it before the form shows.
    private var showsUnreadable: Bool {
        viewModel.draftFailure == .read || (offersCameraCopy && viewModel.cameraCopy.isUnreadable)
    }

    private var retryDraft: (() -> Void)? {
        viewModel.draftFailure == .write ? { viewModel.saveDraftNow() } : nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if viewModel.draftFailure == .read {
                    unreadablePage(UnreadableMemoryDraft(
                        retry: { viewModel.restoreDraft() },
                        recover: viewModel.recoverableDraft == nil ? nil : { viewModel.recoverDraft() },
                        delete: discard
                    ))
                } else if offersCameraCopy, case let .unreadable(readable) = viewModel.cameraCopy {
                    unreadablePage(UnreadableMemoryDraft(
                        contents: .cameraPhoto,
                        retry: { viewModel.restoreCameraDraft() },
                        recover: readable == nil ? nil : { viewModel.recoverCameraCopy() },
                        delete: { viewModel.discardCameraCopy() }
                    ))
                } else {
                    page(steps[0])
                }
            }
            .navigationDestination(for: NewMemoryStep.self) { page($0) }
        }
        .alert(Text(.memoriesEditorDiscardTitle), isPresented: $isConfirmingDiscard) {
            Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
            Button(role: .destructive, action: discard) { Text(.memoriesEditorDiscardAction) }
                .accessibilityIdentifier("memories.editor.discard")
        } message: {
            Text(.memoriesEditorDiscardMessage)
        }
        .alert(Text(.memoriesEditorDraftCancelTitle), isPresented: $isConfirmingDraftCancel) {
            Button(action: keep) { Text(.memoriesEditorDraftCancelKeep) }
                .accessibilityIdentifier("memories.editor.draftCancel.keep")
            Button(role: .destructive, action: discard) { Text(.memoriesEditorDraftCancelDelete) }
                .accessibilityIdentifier("memories.editor.draftCancel.delete")
            Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
        } message: {
            Text(.memoriesEditorDraftCancelMessage)
        }
        .presentationBackground(.paeoniaBackgroundPrimary)
        // Only a saved draft can be swiped away, and not while a pick still loads.
        .interactiveDismissDisabled(
            isSaving || viewModel.draftNeedsSaving || viewModel.draftFailure == .write
                || viewModel.loadingMediaCount > 0
        )
        .task(id: draft.wrappedValue.media.map(\.id)) { await readPhotos() }
    }

    @ViewBuilder
    private func page(_ step: NewMemoryStep) -> some View {
        Group {
            switch step {
            case .pictures:
                NewMemoryPicturesStep(
                    draft: draft,
                    loadingCount: viewModel.loadingMediaCount,
                    importMedia: viewModel.importMedia,
                    retryDraft: retryDraft,
                    onNext: { goOn(from: step) }
                )
            case .words:
                NewMemoryWordsStep(draft: draft, retryDraft: retryDraft, onNext: { goOn(from: step) })
            case .dayAndPlace:
                NewMemoryDayStep(
                    draft: draft,
                    photoSpots: photoSpots,
                    photoPlaces: photoPlaces,
                    knownPlaces: viewModel.knownPlaces,
                    isSaving: isSaving,
                    isSaved: hasSaved,
                    isLoadingMedia: viewModel.loadingMediaCount > 0,
                    retryDraft: retryDraft,
                    onSave: { Task { await save() } }
                )
                .task(id: draft.wrappedValue.media.map(\.id)) { await prepareMoment() }
            }
        }
        .paeoniaScreenBackground()
        .navigationTitle(Text(.memoriesEditorNewTitle))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSaving)
        .toolbar {
            if step == steps[0] { cancelButton }
            ToolbarItem(placement: .principal) {
                NewMemoryProgress(step: (steps.firstIndex(of: step) ?? 0) + 1, count: steps.count)
            }
        }
        // The sheet covers the app's banner, so show it here too. Otherwise a
        // failed save would look like nothing happened.
        .paeoniaBanner(bannerCenter)
    }

    private func unreadablePage(_ choices: UnreadableMemoryDraft) -> some View {
        PaeoniaReadableScroll {
            choices.padding(.vertical, PaeoniaSpacing.space16)
        }
        .paeoniaScreenBackground()
        .navigationTitle(Text(.memoriesEditorNewTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { cancelButton }
    }

    private var cancelButton: some ToolbarContent {
        let title: LocalizedStringResource = showsUnreadable ? .commonClose : .commonCancel
        return ToolbarItem(placement: .cancellationAction) {
            Button(role: .cancel, action: cancel) {
                if dynamicTypeSize.isAccessibilitySize { Image(systemName: "xmark") } else { Text(title) }
            }
            .tint(.paeoniaTextPrimary)
            .disabled(isSaving)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("memories.editor.cancel")
        }
    }
}

private extension NewMemoryEditor {
    func goOn(from step: NewMemoryStep) {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        path = Array(steps[1...(index + 1)])
    }

    /// Cancel on a memory with content lets the person choose whether to keep the draft or
    /// delete it.
    func cancel() {
        if showsUnreadable {
            dismiss()
        } else if viewModel.draftFailure == .write {
            isConfirmingDiscard = true
        } else if !viewModel.draft.isEmpty || viewModel.draftNeedsSaving {
            isConfirmingDraftCancel = true
        } else {
            discard()
        }
    }

    func keep() {
        viewModel.saveDraftNow()
        guard viewModel.draftFailure == nil, !viewModel.draftNeedsSaving else { return }
        dismiss()
    }

    func discard() {
        viewModel.discardDraft()
        dismiss()
    }

    func save() async {
        let memory = viewModel.draft
        guard memory.hasRequiredWords, viewModel.loadingMediaCount == 0, !isSaving else { return }
        isSaving = true
        saving = memory
        let memoryID = UUID()
        let saved = await viewModel.createMemory(
            memoryID: memoryID,
            title: memory.title,
            date: MemoryTimeline.localDateString(for: memory.day),
            note: memory.note,
            media: memory.media,
            place: memory.place,
            visitID: memory.visitLink(forCardOf: visitID)
        )
        guard saved else {
            saving = nil
            isSaving = false
            return
        }
        MemoryMoment.settle { hasSaved = true }
        viewModel.moment.play(
            viewModel.record(for: memoryID), photos: momentPhotos,
            open: { onSaved?(memoryID) ?? false }, close: { dismiss() }
        )
    }

    func prepareMoment() async {
        // The person can have gone back and changed the photos.
        momentPhotos = nil
        // The Us tab's visit card opens the memory after the form, and celebrates it there.
        guard visitID == nil else { return }
        momentPhotos = await viewModel.moment.prepare(draft.wrappedValue.media)
    }

    /// Reads the day and the spots from the photos' own data. The day becomes the memory's
    /// until the person picks one, and the spots only suggest places. The city and the places
    /// around a spot come from Apple's map service, as in the place sheet.
    func readPhotos() async {
        guard saving == nil else { return }
        let photos = viewModel.draft.media.compactMap(\.photoData)
        let today = MemoryTimeline.localDateString(for: Date())
        let day = PhotoDay.defaultDay(of: await PhotoDay.days(in: photos), today: today)
        let spots = await PhotoLocation.spots(in: photos)
        guard !Task.isCancelled else { return }
        followPhotos(to: day)
        photoSpots = spots
        // The search sheet has the rest.
        let places = await MemoryPlaceLookup.photoPlaces(at: spots, limit: 4)
        guard !Task.isCancelled else { return }
        photoPlaces = places
    }

    private func followPhotos(to day: String?) {
        defer { photoDay = day }
        var next = viewModel.draft
        guard !next.isDateChosen, day != photoDay else { return }
        next.date = day.flatMap { MemoryTimeline.pickerDate(forLocalDate: $0) } ?? Date()
        viewModel.updateDraft(next)
    }
}
