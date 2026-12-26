import SwiftUI

/// What the page and the envelope show of a hidden letter.
struct HiddenLetter {
    var words = ""
    var card = LetterTemplate.Key.missYou
    var hasPhoto = false
    var arrives: Date?
    /// Whose clock the time is told by. Nil when it is the author's own.
    var partnerZone: TimeZone?

    init(_ composer: LetterComposer) {
        guard let draft = composer.draft else { return }
        words = draft.content.body
        card = draft.content.templateKey
        hasPhoto = draft.content.photo != nil || draft.content.storedPhotoID != nil
        if case let .at(date) = draft.content.delivery {
            arrives = date
            partnerZone = draft.content.delivery.toldZone(partnerZone: composer.partnerZone)
        }
    }
}

/// The sheet the letter is written on: the words, and under them the photo and the picture on the
/// card. The row keeps its own height, so the words never run under a picture.
struct HiddenLetterSheet<Words: View, Pictures: View>: View {
    @ViewBuilder let words: Words
    @ViewBuilder let pictures: Pictures

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            words
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            HStack(alignment: .bottom) { pictures }
        }
        .padding(PaeoniaSpacing.space12)
        .background(
            Color.paeoniaEnvelopePaper,
            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius8, style: .continuous)
        )
    }
}

/// The same sheet once it is written, on its way into the envelope.
struct HiddenLetterCopy: View {
    let letter: HiddenLetter
    let photo: UIImage?

    var body: some View {
        HiddenLetterSheet {
            Text(verbatim: letter.words)
                .font(.hiddenLetter)
                .foregroundStyle(.paeoniaTextInverse)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, HiddenLetterEditor.inset.height)
                .padding(.horizontal, HiddenLetterEditor.inset.width)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        } pictures: {
            if letter.hasPhoto { HiddenLetterPhoto(image: photo, isLoading: false) }
            Spacer(minLength: 0)
            HiddenLetterCard(card: letter.card)
        }
        .accessibilityHidden(true)
    }
}

/// Writes on the sheet itself, without a frame of its own.
struct HiddenLetterEditor: View {
    @Binding var text: String
    let partnerName: String
    @FocusState.Binding var isFocused: Bool

    /// The room a text view keeps around its words.
    static let inset = CGSize(width: 5, height: 8)

    var body: some View {
        TextEditor(text: $text)
            .focused($isFocused)
            .font(.hiddenLetter)
            .foregroundStyle(.paeoniaTextInverse)
            .tint(.paeoniaAccentPrimary)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .accessibilityLabel(Text(.mailComposerNotePlaceholder(partnerName)))
            .accessibilityIdentifier("mail.hide.words")
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(.mailComposerNotePlaceholder(partnerName))
                        .font(.hiddenLetter)
                        .foregroundStyle(Color.paeoniaTextInverse.paeoniaShade(.strong))
                        .padding(.vertical, Self.inset.height)
                        .padding(.horizontal, Self.inset.width)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// The author's photo as a small print lying on the sheet.
struct HiddenLetterPhoto: View {
    /// Nil while it loads, and when it can't be shown.
    let image: UIImage?
    let isLoading: Bool

    var body: some View {
        ZStack {
            Color.paeoniaTextInverse.paeoniaShade(.subtle)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if isLoading {
                ProgressView().tint(.paeoniaTextInverse)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(Color.paeoniaTextInverse.paeoniaShade(.strong))
            }
        }
        .frame(width: 92, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .padding(5)
        .background(.white, in: RoundedRectangle(cornerRadius: 5))
        .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 5, y: 2)
        .rotationEffect(.degrees(-4))
        .accessibilityHidden(true)
    }
}

struct HiddenLetterCard: View {
    let card: LetterTemplate.Key

    var body: some View {
        Image(LetterTemplate(card).art)
            .resizable()
            .scaledToFit()
            .frame(width: 62, height: 62)
            .accessibilityHidden(true)
    }
}

private extension Font {
    static let hiddenLetter = Font.system(.title3, design: .serif)
}
