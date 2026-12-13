import SwiftUI
import UIKit

/// The memory form, for a new memory or an edit. Title and date are required. A new
/// memory also needs a note or at least one photo or video, so it always carries something
/// to remember. Media is uploaded only when the memory is saved; the form just stages
/// picked photos and prepared videos until then.
///
/// A new memory should take as few taps as possible: the title is focused when the form
/// opens, Return moves on to the note, the date starts at today, and Save sits in the
/// top bar so the keyboard never covers it.
///
/// A new memory's contents live in a `MemoryDraft` owned by the view model, so the
/// form survives an accidental swipe-down. An edit can't be swiped away while it has
/// changes; Cancel asks before throwing them away.
struct MemoryEditorView: View {
    enum Mode: Equatable {
        case create
        case edit

        var title: LocalizedStringResource {
            switch self {
            case .create:
                .memoriesEditorNewTitle
            case .edit:
                .memoriesEditorEditTitle
            }
        }
    }

    @Binding var draft: MemoryDraft
    var mode: Mode = .create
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
    /// or before the active couple is known). When false the controls are hidden and a note
    /// is required.
    let allowsPhotos: Bool
    /// Places on the couple's other memories, for the place sheet.
    var knownPlaces: [MemoryPlace] = []
    var draftFailure: MemoryDraftFailure?
    var draftNeedsSaving = false
    var onRecoverDraft: (() -> Void)?
    var onRetryDraft: (() -> Void)?
    var onKeepDraft: (() -> Void)?
    var onDiscardDraft: (() -> Void)?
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
    @State private var isConfirmingDraftCancel = false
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
                .keyboardDoneBar(isFocused: focusedField != nil, surface: .paeoniaBackgroundPrimary)
                .navigationTitle(dynamicTypeSize.isAccessibilitySize ? Text(verbatim: "") : navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { editorToolbar }
                .alert(Text(.memoriesEditorDiscardTitle), isPresented: $isConfirmingDiscard) {
                    Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
                    Button(role: .destructive) {
                        if mode == .create { discardNewDraft() } else { discardEdit() }
                    } label: { Text(.memoriesEditorDiscardAction) }
                    .accessibilityIdentifier("memories.editor.discard")
                } message: {
                    Text(hasPartiallySaved ? .memoriesEditorDiscardRemainingMessage : .memoriesEditorDiscardMessage)
                }
                .alert(Text(.memoriesEditorDraftCancelTitle), isPresented: $isConfirmingDraftCancel) {
                    Button {
                        keepNewDraft()
                    } label: { Text(.memoriesEditorDraftCancelKeep) }
                    .accessibilityIdentifier("memories.editor.draftCancel.keep")
                    Button(role: .destructive) {
                        discardNewDraft()
                    } label: { Text(.memoriesEditorDraftCancelDelete) }
                    .accessibilityIdentifier("memories.editor.draftCancel.delete")
                    Button(role: .cancel) {} label: { Text(.memoriesEditorDiscardKeepEditing) }
                } message: {
                    Text(.memoriesEditorDraftCancelMessage)
                }
        }
        // The sheet covers the app's banner, so show it here too. Otherwise a
        // failed save would look like nothing happened.
        .paeoniaBanner(bannerCenter)
        .presentationBackground(.paeoniaBackgroundPrimary)
        // Only a persisted new draft can be swiped away, and not while a pick still loads.
        // Edits require an explicit discard, and every form stays open while saving.
        .interactiveDismissDisabled(
            isSaving || hasUnsavedEdits || draftNeedsSaving || draftFailure == .write || loadingMediaCount > 0
        )
        .onAppear {
            switch mode {
            case .create:
                guard draftFailure != .read else { return }
                if draft.title.isEmpty {
                    focusedField = .title
                } else if draft.note.isEmpty {
                    focusedField = .note
                }
            case .edit:
                if initialDraft == nil {
                    initialDraft = draft
                }
            }
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                if dynamicTypeSize.isAccessibilitySize {
                    navigationTitle
                        .font(PaeoniaTypography.title)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                if draftFailure == .read {
                    UnreadableMemoryDraft(
                        retry: { onRetryDraft?() },
                        recover: onRecoverDraft,
                        delete: discardNewDraft
                    )
                } else {
                    editorFields.disabled(isSaving)
                }
            }
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.top, PaeoniaSpacing.space16)
            .padding(.bottom, PaeoniaSpacing.space24)
            .paeoniaReadableWidth()
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var editorFields: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            statusMessages
            if draftFailure == .write {
                Text(.memoriesDraftSaveFailed)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                draftRetryButton
            }
            if isMemoryRemoved {
                MemoryRemovedNotice(copyableText: draft.copyableText)
            }
            photoFields
            if let requirement {
                Text(requirement)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        // Photos and videos come first so the keyboard, which opens on the title, never
        // covers them.
        if allowsPhotos || !existingMedia.isEmpty {
            MemoryEditorPhotosField(
                media: $draft.media,
                existingDescriptions: $draft.existingDescriptions,
                removedExistingMediaIDs: $removedExistingMediaIDs,
                loadingCount: $loadingMediaCount,
                isDiscarded: $isDiscarded,
                existingMedia: existingMedia,
                currentUserID: currentUserID,
                allowsPhotos: allowsPhotos,
                isSaving: isSaving
            )
        }
    }

    private var draftRetryButton: some View {
        Button { onRetryDraft?() } label: { Text(.commonTryAgain) }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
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
                characterLimit: isNoteTooLong ? nil : MemoryDataService.noteCharacterLimit
            )

            noteMessage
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
                    Text(draftFailure == .read ? .commonClose : .commonCancel)
                }
            }
            .tint(.paeoniaTextPrimary)
            .disabled(isSaving)
            .accessibilityLabel(Text(draftFailure == .read ? .commonClose : .commonCancel))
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
        Text(mode.title)
    }

    // MARK: - State

    /// The person emptied a note they already have. The server can't remove a note, so
    /// saving would quietly keep the old one.
    private var isClearingExistingNote: Bool {
        mode == .edit && hasExistingNote && draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var requirement: LocalizedStringResource? {
        guard draftFailure != .read, !isMemoryRemoved else { return nil }
        if draft.title.trimmedNonEmpty == nil { return .memoriesEditorNeedsTitle }
        guard mode == .create, draft.note.trimmedNonEmpty == nil, draft.media.isEmpty else { return nil }
        return allowsPhotos ? .memoriesEditorNeedsContent : .memoriesEditorNeedsNote
    }

    private var canSave: Bool {
        guard !isMemoryRemoved, !isNoteTooLong, draftFailure != .read, loadingMediaCount == 0 else { return false }
        guard (draft.media.map(\.accessibilityText) + Array(draft.existingDescriptions.values))
            .allSatisfy({ !PhotoDescription.isTooLong($0) }) else { return false }
        return requirement == nil && !isClearingExistingNote
    }

    private var hasUnsavedEdits: Bool {
        guard mode == .edit, let initialDraft else { return false }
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

    /// Cancel on a new memory with content lets the person choose whether to keep the
    /// draft or delete it. Cancel on an edit with changes asks before throwing them away.
    private func cancel() {
        switch mode {
        case .create:
            if draftFailure == .read {
                dismiss()
            } else if draftFailure == .write {
                isConfirmingDiscard = true
            } else if !draft.isEmpty || draftNeedsSaving {
                isConfirmingDraftCancel = true
            } else {
                discardNewDraft()
            }
        case .edit:
            if hasUnsavedEdits {
                isConfirmingDiscard = true
            } else {
                discardEdit()
            }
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

    private func keepNewDraft() {
        onKeepDraft?()
        dismiss()
    }

    private func discardNewDraft() {
        isDiscarded = true
        if let onDiscardDraft { onDiscardDraft() } else { draft = MemoryDraft() }
        dismiss()
    }

    /// An edit's picks live only in this form, so their prepared videos go with it.
    private func discardEdit() {
        isDiscarded = true
        MemoryDraftMedia.deleteVideoFiles(of: draft.media)
        dismiss()
    }
}

private extension MemoryEditorView {
    var isNoteTooLong: Bool {
        MemoryDataService.isOverLimit(draft.note, MemoryDataService.noteCharacterLimit)
    }

    @ViewBuilder var noteMessage: some View {
        if isNoteTooLong {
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
