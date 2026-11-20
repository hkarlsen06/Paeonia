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
                .keyboardDismissable()
                .navigationTitle(navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !dynamicTypeSize.isAccessibilitySize {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .cancel) { cancel() } label: {
                                Text(.commonCancel)
                            }
                            .disabled(isSaving)
                            .accessibilityIdentifier("memories.editor.cancel")
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            saveButton
                        }
                    }
                }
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
            isSaving || hasUnsavedEdits || draftNeedsSaving || draftFailure != nil || loadingMediaCount > 0
        )
        .onAppear {
            switch mode {
            case .create:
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
                if draftFailure == .read {
                    Text(.memoriesDraftLoadFailed)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextPrimary)
                    draftRetryButton
                    if dynamicTypeSize.isAccessibilitySize { accessibleActions }
                } else {
                    editorFields
                }
            }
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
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
            if dynamicTypeSize.isAccessibilitySize {
                navigationTitle
                    .font(PaeoniaTypography.title)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if isMemoryRemoved {
                MemoryRemovedNotice(copyableText: draft.copyableText)
            }
            photoFields
            titleField
            noteField
            dateField
            MemoryPlaceField(place: $draft.place, media: draft.media, knownPlaces: knownPlaces)
                .disabled(isSaving)
            if dynamicTypeSize.isAccessibilitySize {
                accessibleActions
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

    private var saveButton: some View {
        Button {
            Task { await save() }
        } label: {
            if isSaving {
                ProgressView()
            } else {
                Text(.memoriesEditorSave)
            }
        }
        .disabled(!canSave || isSaving)
        .accessibilityIdentifier("memories.editor.save")
    }

    /// Native navigation bars stay compact. These actions grow with the form at accessibility sizes.
    private var accessibleActions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                Task { await save() }
            } label: {
                Text(.memoriesEditorSave)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSaving))
            .disabled(!canSave || isSaving)
            .accessibilityIdentifier("memories.editor.save")
            Button(role: .cancel) { cancel() } label: { Text(.commonCancel) }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .disabled(isSaving)
                .accessibilityIdentifier("memories.editor.cancel")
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

    private var canSave: Bool {
        guard !isMemoryRemoved, !isNoteTooLong, draftFailure != .read, loadingMediaCount == 0 else { return false }
        guard MemoryEditorPhotosField.photosOverLimit(
            staged: draft.media.count, existing: existingMedia, removed: removedExistingMediaIDs,
            currentUserID: currentUserID) == 0
        else { return false }
        guard (draft.media.map(\.accessibilityText) + Array(draft.existingDescriptions.values))
            .allSatisfy({ $0.unicodeScalars.count <= 10_000 }) else { return false }
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        switch mode {
        case .create:
            return !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.media.isEmpty
        case .edit:
            return !isClearingExistingNote
        }
    }

    private var hasUnsavedEdits: Bool {
        guard mode == .edit, !isMemoryRemoved, let initialDraft else { return false }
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
            if draftFailure != nil {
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

/// Shown in the edit form when the partner deleted the memory. Explains why it can't be
/// saved and offers to copy the typed text first.
private struct MemoryRemovedNotice: View {
    let copyableText: String

    @State private var didCopyText = false

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.memoriesEditorRemovedTitle)
                .font(PaeoniaTypography.body.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            Text(.memoriesEditorRemovedMessage)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            if !copyableText.isEmpty {
                Button {
                    UIPasteboard.general.string = copyableText
                    didCopyText = true
                } label: {
                    Label {
                        Text(didCopyText ? .memoriesEditorRemovedCopied : .memoriesEditorRemovedCopy)
                    } icon: {
                        Image(systemName: didCopyText ? "checkmark" : "doc.on.doc").accessibilityHidden(true)
                    }
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
            }
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaBackgroundSecondary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
