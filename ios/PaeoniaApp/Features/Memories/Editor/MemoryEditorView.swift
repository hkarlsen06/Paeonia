import SwiftUI
import UIKit

/// The form for a memory that is already saved, all on one page. A new memory is made in steps
/// (`NewMemoryEditor`). Title and date are required. Media is uploaded only when the edit is
/// saved; the form just stages picked photos and prepared videos until then.
///
/// Save sits in the top bar so the keyboard never covers it. An edit can't be swiped away while
/// it has changes; Cancel asks before throwing them away.
struct MemoryEditorView: View {
    @Binding var draft: MemoryDraft
    var existingMedia: [MemoryMediaSnapshot] = []
    var currentUserID: UUID?
    /// Whether the person already has a note on this memory. Notes can be changed but
    /// not removed, so the form explains that instead of quietly keeping the old note.
    var hasExistingNote = false
    /// True when the memory being edited no longer exists (the partner deleted it). The
    /// form stays open so the typed text isn't lost, explains why it can't be saved,
    /// and offers to copy the text.
    var isMemoryRemoved = false
    /// Set once the memory joined another memory for the same visit, which the form now edits.
    var join: MemoryJoinNotice?
    /// Whether photo and video attachment is available (false in scenarios that leave it out,
    /// or before the active couple is known). When false the controls are hidden.
    let allowsPhotos: Bool
    /// Places on the couple's other memories, for the place sheet.
    var knownPlaces: [MemoryPlace] = []
    /// Reports a full save, a failure, or the saved baseline after a partial save.
    /// Unsaved input stays in the form.
    let onSave: (
        _ title: String,
        _ date: String,
        _ note: String,
        _ media: [MemoryDraftMedia],
        _ removedMedia: [MemoryMediaSnapshot],
        _ place: MemoryPlace?
    ) async -> MemorySaveResult

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var loadingMediaCount = 0
    @State private var isDiscarded = false
    @State private var isSaving = false
    @State private var isConfirmingDiscard = false
    @State private var removedExistingMediaIDs: Set<UUID> = []
    /// The edit form as it opened, to tell whether anything changed.
    @State private var initialDraft: MemoryDraft?
    @State private var hasPartiallySaved = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case title
        case note
    }

    var body: some View {
        NavigationStack {
            form
                .paeoniaScreenBackground()
                .scrollDismissesKeyboard(.interactively)
                .dismissesKeyboardOnBackgroundTap()
                .keyboardDoneBar(isFocused: focusedField != nil)
                .navigationTitle(dynamicTypeSize.isAccessibilitySize ? Text(verbatim: "") : navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { editorToolbar }
                .alert(Text(.memoriesEditorDiscardTitle), isPresented: $isConfirmingDiscard) {
                    Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
                    Button(role: .destructive, action: discardEdit) { Text(.memoriesEditorDiscardAction) }
                        .accessibilityIdentifier("memories.editor.discard")
                } message: {
                    Text(hasPartiallySaved ? .memoriesEditorDiscardRemainingMessage : .memoriesEditorDiscardMessage)
                }
        }
        // The sheet covers the app's banner, so show it here too. Otherwise a
        // failed save would look like nothing happened.
        .paeoniaBanner(bannerCenter)
        .presentationBackground(.paeoniaBackgroundPrimary)
        // Changes require an explicit discard, and the form stays open while saving or while a
        // pick still loads.
        .interactiveDismissDisabled(isSaving || hasUnsavedEdits || loadingMediaCount > 0)
        .linksWait(while: hasUnsavedEdits || loadingMediaCount > 0)
        .onAppear {
            if initialDraft == nil { initialDraft = draft }
        }
    }

    private var form: some View {
        PaeoniaReadableScroll {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                if dynamicTypeSize.isAccessibilitySize {
                    navigationTitle
                        .font(PaeoniaTypography.title)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .paeoniaLabelInset()
                }
                editorFields.disabled(isSaving)
            }
            .padding(.top, PaeoniaSpacing.space16)
            .padding(.bottom, PaeoniaSpacing.space24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var editorFields: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            statusMessages
                .paeoniaLabelInset()
            if isMemoryRemoved {
                MemoryRemovedNotice(copyableText: draft.copyableText)
            }
            photoFields
            if let requirement {
                Text(requirement)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .paeoniaLabelInset()
                    .accessibilityIdentifier("memories.editor.requirement")
            }
            titleField
            noteField
            PaeoniaCard(padding: PaeoniaSpacing.space16, surface: .raised) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                    dateField.frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                    Divider()
                    MemoryPlaceField(place: $draft.place, media: draft.media, knownPlaces: knownPlaces)
                }
            }
        }
    }

    @ViewBuilder
    private var photoFields: some View {
        // Photos and videos come first so the keyboard never covers them.
        if allowsPhotos || !existingMedia.isEmpty {
            MemoryEditorPhotosField(
                media: $draft.media,
                existingDescriptions: $draft.existingDescriptions,
                removedExistingMediaIDs: $removedExistingMediaIDs,
                loadingCount: loadingMediaCount,
                importMedia: importMedia,
                existingMedia: existingMedia,
                currentUserID: currentUserID,
                allowsPhotos: allowsPhotos,
                isSaving: isSaving
            )
        }
    }

    // MARK: - Fields

    private var titleField: some View {
        MemoryTextField(
            text: $draft.title,
            placeholder: .memoriesEditorTitlePlaceholder,
            isFocused: $focusedField,
            field: .title,
            lineLimit: nil,
            characterLimit: MemoryDataService.titleCharacterLimit,
            onReturn: { focusedField = .note }
        )
        .submitLabel(.next)
    }

    private var dateField: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
        return layout {
            Text(.memoriesEditorDateLabel)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            // A memory is something that already happened, so the latest choice is today.
            // The bound is the end of today: an edit's date sits at noon, which can still
            // be ahead of the clock in the morning.
            DatePicker(
                selection: $draft.date,
                in: ...endOfToday,
                displayedComponents: [.date]
            ) {
                Text(.memoriesEditorDateLabel)
            }
            .labelsHidden()
            .tint(.paeoniaAccentPrimary)
        }
    }

    private var noteField: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            MemoryTextField(
                text: $draft.note,
                placeholder: .memoriesEditorNotePlaceholder,
                isFocused: $focusedField,
                field: .note,
                lineLimit: 3...8,
                // A note that is already too long, such as one the form put a title above when the
                // memory joined, stays whole until the person shortens it.
                characterLimit: draft.isNoteTooLong ? nil : MemoryDataService.noteCharacterLimit
            )

            noteMessage
                .paeoniaLabelInset()
        }
        .animation(PaeoniaMotion.stateChange, value: isClearingExistingNote)
    }
}

extension MemoryEditorView {
    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .cancel) { cancel() } label: {
                if dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "xmark")
                } else {
                    Text(.commonCancel)
                }
            }
            .tint(.paeoniaTextPrimary)
            .disabled(isSaving)
            .accessibilityLabel(Text(.commonCancel))
            .accessibilityIdentifier("memories.editor.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            PaeoniaToolbarConfirmation(.memoriesEditorSave, isLoading: isSaving) {
                Task { await save() }
            }
            .disabled(!canSave)
            .accessibilityHint(requirement.map { Text($0) } ?? Text(verbatim: ""))
            .accessibilityIdentifier("memories.editor.save")
        }
    }

    private var navigationTitle: Text {
        Text(.memoriesEditorEditTitle)
    }

    // MARK: - State

    /// The person emptied a note they already have. The server can't remove a note, so
    /// saving would quietly keep the old one.
    private var isClearingExistingNote: Bool {
        hasExistingNote && draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var requirement: LocalizedStringResource? {
        !isMemoryRemoved && draft.title.trimmedNonEmpty == nil ? .memoriesEditorNeedsTitle : nil
    }

    private var canSave: Bool {
        guard !isMemoryRemoved, !draft.isNoteTooLong, loadingMediaCount == 0 else { return false }
        guard (draft.media.map(\.accessibilityText) + Array(draft.existingDescriptions.values))
            .allSatisfy({ !PhotoDescription.isTooLong($0) }) else { return false }
        return requirement == nil && !isClearingExistingNote
    }

    private var hasUnsavedEdits: Bool {
        guard let initialDraft else { return false }
        return draft.existingDescriptions != initialDraft.existingDescriptions
            || draft.title != initialDraft.title
            || draft.note != initialDraft.note
            || draft.place != initialDraft.place
            || !draft.media.isEmpty
            || !removedExistingMediaIDs.isEmpty
            || MemoryTimeline.localDateString(for: draft.date) != MemoryTimeline.localDateString(for: initialDraft.date)
    }

    private var endOfToday: Date {
        Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()
    }

    // MARK: - Actions

    /// Cancel on an edit with changes asks before throwing them away.
    private func cancel() {
        if hasUnsavedEdits {
            isConfirmingDiscard = true
        } else {
            discardEdit()
        }
    }

    private func save() async {
        guard canSave, !isSaving else { return }
        focusedField = nil
        isSaving = true
        defer { isSaving = false }

        let saved = await onSave(
            draft.title,
            MemoryTimeline.localDateString(for: draft.date),
            draft.note,
            draft.media,
            existingMedia.filter { removedExistingMediaIDs.contains($0.memoryMediaID) },
            draft.place
        )
        switch saved {
        case .saved:
            dismiss()
        case .failed:
            break
        case .partial(let record):
            hasPartiallySaved = true
            if let record {
                initialDraft = draft.savedBaseline(from: record)
                let visibleIDs = Set(record.snapshot.media.filter(\.isVisible).map(\.memoryMediaID))
                removedExistingMediaIDs.formIntersection(visibleIDs)
            }
        }
    }

    /// An edit's picks live only in this form, so one that loads after the edit was thrown away is dropped.
    private func importMedia(_ count: Int) -> MemoryMediaLanding {
        loadingMediaCount += count
        return { loaded in
            loadingMediaCount -= count
            guard !isDiscarded else {
                MemoryDraftMedia.deleteVideoFiles(of: loaded)
                return false
            }
            draft.media += loaded
            return true
        }
    }

    /// An edit's picks live only in this form, so their prepared videos go with it.
    private func discardEdit() {
        isDiscarded = true
        MemoryDraftMedia.deleteVideoFiles(of: draft.media)
        dismiss()
    }
}

private extension MemoryEditorView {
    @ViewBuilder var noteMessage: some View {
        if draft.isNoteTooLong {
            Text(.memoriesEditorNoteTooLong)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        } else if isClearingExistingNote {
            Text(.memoriesEditorNoteRequired)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder var statusMessages: some View {
        if hasPartiallySaved {
            Text(.memoriesEditorPartialSaveMessage)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
        }
        if let join {
            Text(verbatim: join.message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
        }
    }
}
