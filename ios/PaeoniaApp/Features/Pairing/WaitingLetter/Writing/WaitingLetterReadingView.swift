import SwiftUI

/// The letter as the partner will read it. Every sentence can be changed or deleted here, and the
/// whole letter can be deleted. One that was given but isn't sent can only be read or deleted.
struct WaitingLetterReadingView: View {
    let letter: WaitingLetterModel

    @State private var sentenceToDelete: WaitingLetter.Sentence?
    @State private var isDeletingLetter = false
    @Environment(\.dismiss) private var dismiss

    private var sentences: [WaitingLetter.Sentence] { letter.letter?.sentences ?? [] }

    var body: some View {
        NavigationStack {
            PaeoniaReadableScroll {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                    if letter.isUnsaved { WaitingLetterUnsavedNote() }
                    if !sentences.isEmpty { written }
                    if letter.unfinished.isStarted, letter.given == nil { unfinished }
                    deleteLetterButton
                }
                .padding(.vertical, PaeoniaSpacing.space16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(.paeoniaBackgroundPrimary)
            .navigationTitle(Text(.waitingLetterReadTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { dismiss() }
                        .accessibilityIdentifier("waitingLetter.read.close")
                }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(.paeoniaBackgroundPrimary)
        .onChange(of: letter.letter?.hasContent == true) { _, hasContent in
            if !hasContent { dismiss() }
        }
        .onDisappear { letter.removeEmptySentences() }
    }

    private var written: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if letter.given == nil {
                Text(.waitingLetterReadMessage)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PaeoniaCard(padding: PaeoniaSpacing.space20, surface: .raised) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                    if let given = letter.given {
                        Text(verbatim: given.send.content.body)
                            .font(.system(.title3, design: .serif))
                            .foregroundStyle(.paeoniaTextPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(sentences.enumerated()), id: \.element.id) { index, sentence in
                            WaitingLetterSentenceRow(
                                number: index + 1,
                                sentence: sentence,
                                onChange: { letter.rewrite(sentence.id, as: $0) },
                                onDelete: { sentenceToDelete = sentence }
                            )
                        }
                    }
                }
            }
        }
        .alert(Text(.waitingLetterReadDeleteTitle), isPresented: isDeletingSentence, presenting: sentenceToDelete) {
            sentence in
            Button(role: .destructive) {
                withAnimation(PaeoniaMotion.stateChange) { letter.remove(sentence.id) }
            } label: {
                Text(.waitingLetterReadDeleteAction)
            }
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        } message: { _ in
            Text(.waitingLetterReadDeleteMessage)
        }
    }

    private var isDeletingSentence: Binding<Bool> {
        Binding { sentenceToDelete != nil } set: { if !$0 { sentenceToDelete = nil } }
    }

    /// The sentence still on the paper. The partner won't get it unless it is put in.
    private var unfinished: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.waitingLetterReadUnfinished)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)

            Text(verbatim: letter.unfinished.sentence(letter.beginning))
                .font(.system(.title3, design: .serif))
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !letter.isFull {
                Button {
                    PaeoniaHaptics.confirmed()
                    withAnimation(PaeoniaMotion.stateChange) { _ = letter.putInEnvelope() }
                } label: {
                    Text(.waitingLetterReadAdd)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier("waitingLetter.add")
            }
        }
    }

    private var deleteLetterButton: some View {
        Button(role: .destructive) {
            isDeletingLetter = true
        } label: {
            Text(.waitingLetterReadDeleteAll)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("waitingLetter.deleteAll")
        .alert(Text(.waitingLetterReadDeleteAllTitle), isPresented: $isDeletingLetter) {
            Button(role: .destructive) {
                PaeoniaHaptics.destructiveActionConfirmed()
                letter.deleteLetter()
            } label: {
                Text(.waitingLetterReadDeleteAction)
            }
            .accessibilityIdentifier("waitingLetter.deleteAll.confirm")
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        } message: {
            Text(letter.given == nil ? .waitingLetterReadDeleteAllMessage : .waitingLetterReadDeleteGivenMessage)
        }
    }
}

/// One sentence, changed in place. Tapping it brings its delete button, so the letter reads as a
/// letter and not as a list.
private struct WaitingLetterSentenceRow: View {
    let number: Int
    let sentence: WaitingLetter.Sentence
    let onChange: (String) -> Void
    let onDelete: () -> Void

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(
        number: Int, sentence: WaitingLetter.Sentence,
        onChange: @escaping (String) -> Void, onDelete: @escaping () -> Void
    ) {
        self.number = number
        self.sentence = sentence
        self.onChange = onChange
        self.onDelete = onDelete
        _text = State(initialValue: sentence.text)
    }

    private var room: Int { WaitingLetter.maxSentenceLength - LetterBody.length(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaeoniaMultilineTextField(
                text: $text, label: .waitingLetterReadSentence(number), onReturn: { isFocused = false }
            )
            .font(.system(.title3, design: .serif))
            .foregroundStyle(.paeoniaTextPrimary)
            .tint(.paeoniaAccentPrimary)
            .submitLabel(.done)
            .focused($isFocused)
            .padding(.vertical, PaeoniaSpacing.space8)
            .accessibilityAction(named: Text(.waitingLetterReadDelete), onDelete)

            if isFocused {
                HStack(spacing: PaeoniaSpacing.space8) {
                    Button(role: .destructive, action: onDelete) {
                        Text(.waitingLetterReadDelete)
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    // The words line up with the sentence.
                    .padding(.leading, -PaeoniaSpacing.space12)
                    .accessibilityIdentifier("waitingLetter.sentence.delete")

                    Spacer(minLength: 0)

                    if room <= 40 {
                        Text(.commonCharactersLeft(room))
                            .font(PaeoniaTypography.caption)
                            .monospacedDigit()
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: isFocused)
        .onChange(of: text) { old, typed in
            let fitting = WaitingLetter.limited(typed, from: old, after: nil)
            if fitting != typed { text = fitting }
            onChange(fitting)
        }
    }
}

/// The phone refused the last save, most often because it is full. The words are still on screen.
struct WaitingLetterUnsavedNote: View {
    var body: some View {
        Label {
            Text(.waitingLetterWriteUnsaved)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaWarning)
        .accessibilityIdentifier("waitingLetter.unsaved")
        .onAppear {
            AccessibilityNotification.Announcement(String(localized: .waitingLetterWriteUnsaved)).post()
        }
    }
}
