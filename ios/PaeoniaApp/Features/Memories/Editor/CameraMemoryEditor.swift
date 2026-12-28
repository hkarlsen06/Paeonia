import SwiftUI

/// The photo just taken with the camera button, made into a memory on one page: a title, today,
/// and a place if the person wants one. Present it in a sheet that calls `keepCameraDraft()`
/// when it closes, so a swipe down leaves the photo in the new-memory draft.
///
/// When a draft already waits, the photo never replaces it. The form then can't be swiped away,
/// and Cancel offers to add the photo to that draft.
struct CameraMemoryEditor: View {
    let viewModel: MemoriesViewModel
    /// Called with the memory's id once it is saved, before the form closes. Returns whether the memory's
    /// screen opened under the form, which lets the memory's moment play (`MemoryMoment`).
    var onSaved: (UUID) -> Bool = { _ in false }

    /// The saved photo, shown while the sheet closes.
    @State private var saving: MemoryDraft?
    /// As in `NewMemoryEditor`.
    @State private var isSaving = false
    @State private var hasSaved = false
    @State private var isConfirmingCancel = false
    @State private var isPickingPlace = false
    @State private var image: UIImage?
    /// The photo, for the memory's moment. Nil until it is ready.
    @State private var momentPhotos: [UIImage]?
    @FocusState private var focusedField: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    private enum Field {
        case title
    }

    private var draft: Binding<MemoryDraft> {
        Binding(get: { saving ?? viewModel.cameraDraft }, set: { viewModel.updateCameraDraft($0) })
    }

    var body: some View {
        NavigationStack {
            PaeoniaReadableScroll(fillsHeight: true) {
                VStack(spacing: PaeoniaSpacing.space16) {
                    photo
                    titleField
                    dayAndPlace
                }
                .padding(.top, PaeoniaSpacing.space8)
                .disabled(isSaving)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .dismissesKeyboardOnBackgroundTap()
            .safeAreaInset(edge: .bottom, spacing: 0) { saveButton }
            .paeoniaScreenBackground()
            .navigationTitle(Text(.memoriesEditorNewTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { cancelButton }
            .paeoniaBanner(bannerCenter)
        }
        .modifier(CameraMemoryCancelAlert(
            isPresented: $isConfirmingCancel,
            hasOtherDraft: viewModel.hasDraft,
            onKeep: { dismiss() },
            onDelete: {
                viewModel.discardCameraDraft()
                dismiss()
            }
        ))
        .presentationBackground(.paeoniaBackgroundPrimary)
        .interactiveDismissDisabled(isSaving || viewModel.hasDraft || viewModel.cameraDraftNeedsSaving)
        .sheet(isPresented: $isPickingPlace) {
            MemoryPlaceSheet(
                photoCoordinates: [],
                knownPlaces: viewModel.knownPlaces,
                isChanging: draft.wrappedValue.place != nil
            ) { draft.wrappedValue.place = $0 }
        }
        .onAppear { focusedField = .title }
    }

    private var cancelButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .cancel) { isConfirmingCancel = true } label: {
                if dynamicTypeSize.isAccessibilitySize { Image(systemName: "xmark") } else { Text(.commonCancel) }
            }
            .tint(.paeoniaTextPrimary)
            .disabled(isSaving)
            .accessibilityLabel(Text(.commonCancel))
            .accessibilityIdentifier("memories.camera.cancel")
        }
    }

    private var photo: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Color.paeoniaSurfacePrimary
                .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: PhotoDescription.label(description.wrappedValue)))
                .accessibilityAddTraits(.isImage)
            PhotoDescriptionField(text: description)
        }
        .task(id: draft.wrappedValue.media.first?.id) {
            guard let data = draft.wrappedValue.media.first?.photoData else { return }
            image = await MemoryImageDecoding.downsample(data, maxPixelSize: 1_600)
            momentPhotos = await viewModel.moment.prepare(draft.wrappedValue.media)
        }
    }

    private var description: Binding<String> {
        Binding(
            get: { draft.wrappedValue.media.first?.accessibilityText ?? "" },
            set: { text in
                guard !draft.wrappedValue.media.isEmpty else { return }
                draft.wrappedValue.media[0].accessibilityText = text
            }
        )
    }

    private var titleField: some View {
        MemoryTextField(
            text: draft.title,
            placeholder: .memoriesEditorTitlePlaceholder,
            isFocused: $focusedField,
            field: .title,
            lineLimit: nil,
            characterLimit: MemoryDataService.titleCharacterLimit,
            onReturn: { focusedField = nil }
        )
        .submitLabel(.done)
        .accessibilityIdentifier("memories.camera.title")
    }

    private var dayAndPlace: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
        return layout {
            day
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            place
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PaeoniaSpacing.cardContentPadding)
    }

    /// The form can stay open past midnight.
    private var day: Text {
        let date = draft.wrappedValue.day
        return Calendar.current.isDateInToday(date)
            ? Text(.memoriesCameraToday) : Text(date, format: .dateTime.day().month(.wide))
    }

    private var place: some View {
        let chosen = draft.wrappedValue.place
        return HStack(spacing: PaeoniaSpacing.space4) {
            Button { isPickingPlace = true } label: {
                Group {
                    if let chosen { Text(verbatim: chosen.name) } else { Text(.memoriesMapAddPlace) }
                }
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .multilineTextAlignment(.leading)
                .paeoniaTapTarget()
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityHint(chosen == nil ? Text(verbatim: "") : Text(.memoriesPlaceSheetChangeTitle))
            .accessibilityIdentifier("memories.camera.place")
            if chosen != nil {
                Button { draft.wrappedValue.place = nil } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.paeoniaTextSecondary)
                        .frame(width: PaeoniaSpacing.space32)
                        .paeoniaTapTarget()
                }
                .buttonStyle(.paeoniaPressableRow)
                .accessibilityLabel(Text(.memoriesPlaceRemove))
            }
        }
    }

    private var saveButton: some View {
        let isReady = draft.wrappedValue.hasRequiredWords
        return Button { Task { await save() } } label: { Text(.memoriesEditorSave) }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSaving))
            .disabled(!isReady)
            .accessibilityHint(isReady ? Text(verbatim: "") : Text(.memoriesEditorNeedsTitle))
            .accessibilityIdentifier("memories.camera.save")
            // As in `NewMemoryDayStep`.
            .id(hasSaved)
            .paeoniaBannerBottomEdge()
            .paeoniaReadableWidth()
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.space12)
            .onboardingBottomBarFade()
    }

    private func save() async {
        let memory = viewModel.cameraDraft
        guard memory.hasRequiredWords, !isSaving else { return }
        focusedField = nil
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
            from: .camera
        )
        guard saved else {
            saving = nil
            isSaving = false
            return
        }
        MemoryMoment.settle { hasSaved = true }
        viewModel.moment.play(
            viewModel.record(for: memoryID), photos: momentPhotos, open: { onSaved(memoryID) }, close: { dismiss() }
        )
    }
}

/// Asks what happens to the photo. With a draft already waiting it can join that draft, and
/// otherwise it becomes the draft.
private struct CameraMemoryCancelAlert: ViewModifier {
    @Binding var isPresented: Bool
    let hasOtherDraft: Bool
    let onKeep: () -> Void
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            Text(hasOtherDraft ? .memoriesCameraKeepTitle : .memoriesEditorDraftCancelTitle), isPresented: $isPresented
        ) {
            Button(action: onKeep) {
                Text(hasOtherDraft ? .memoriesCameraKeepAdd : .memoriesEditorDraftCancelKeep)
            }
            .accessibilityIdentifier("memories.camera.keep")
            Button(role: .destructive, action: onDelete) {
                Text(hasOtherDraft ? .memoriesCameraKeepDelete : .memoriesEditorDraftCancelDelete)
            }
            .accessibilityIdentifier("memories.camera.delete")
            Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
        } message: {
            Text(hasOtherDraft ? .memoriesCameraKeepMessage : .memoriesEditorDraftCancelMessage)
        }
    }
}
