import SwiftUI

/// The second step: a title, and a note. With photos the note is optional. Without any it is
/// required, so a memory always holds something to remember.
struct NewMemoryWordsStep: View {
    @Binding var draft: MemoryDraft
    let retryDraft: (() -> Void)?
    let onNext: () -> Void

    @State private var hasOpened = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case title
        case note
    }

    var body: some View {
        NewMemoryPage(title: .memoriesNewWordsTitle, retryDraft: retryDraft, keepsBarOverKeyboard: true) {
            if !draft.media.isEmpty { NewMemoryThumbnails(media: draft.media) }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                titleField
                noteField
                message
            }
        } bar: {
            Button(action: next) { Text(.memoriesNewNext) }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .disabled(!draft.hasRequiredWords)
                .accessibilityHint(draft.missingWords.map { Text($0) } ?? Text(verbatim: ""))
                .accessibilityIdentifier("memories.editor.next")
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissesKeyboardOnBackgroundTap()
        .onAppear(perform: focusFirstEmptyField)
    }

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
        .accessibilityIdentifier("memories.editor.title")
    }

    private var noteField: some View {
        MemoryTextField(
            text: $draft.note,
            placeholder: draft.media.isEmpty ? .memoriesNewNoteRequired : .memoriesNewNoteOptional,
            isFocused: $focusedField,
            field: .note,
            // Three lines leave room for the message over the keyboard.
            lineLimit: 3...8,
            // A draft can hold more than one note's worth after a photo joined it. It stays whole
            // until the person shortens it.
            characterLimit: draft.isNoteTooLong ? nil : MemoryDataService.noteCharacterLimit
        )
        .accessibilityIdentifier("memories.editor.note")
    }

    @ViewBuilder
    private var message: some View {
        if draft.isNoteTooLong {
            Text(.memoriesEditorNoteTooLong)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let missing = draft.missingWords {
            Text(missing)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PaeoniaSpacing.cardContentPadding)
                .accessibilityIdentifier("memories.editor.requirement")
        }
    }

    private func next() {
        focusedField = nil
        onNext()
    }

    /// Only the first time. Coming back from the last step shows what is written, without a
    /// keyboard over it.
    private func focusFirstEmptyField() {
        guard !hasOpened else { return }
        hasOpened = true
        if draft.title.trimmedNonEmpty == nil {
            focusedField = .title
        } else if draft.note.trimmedNonEmpty == nil {
            focusedField = .note
        }
    }
}

/// The picked photos and videos, small, over the words about them.
private struct NewMemoryThumbnails: View {
    let media: [MemoryDraftMedia]

    private let size: CGFloat = 48
    /// What fits beside each other on the narrowest iPhone.
    private let limit = 6

    var body: some View {
        let shown = media.count > limit ? media.prefix(limit - 1) : media[...]
        HStack(spacing: PaeoniaSpacing.space8) {
            ForEach(shown) { item in
                MemoryStagedMediaThumbnail(item: item, size: size, cornerRadius: PaeoniaRadius.radius12)
            }
            if shown.count < media.count {
                Text(verbatim: "+\((media.count - shown.count).formatted())")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: size, height: size)
                    .background(
                        .paeoniaSurfacePrimary,
                        in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                    )
            }
        }
        .accessibilityHidden(true)
    }
}
