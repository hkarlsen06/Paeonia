import SwiftUI

/// What the partner answered, on the note once this person has opened it. It never shows a photo and
/// never plays a recording, because Us is a screen other people may see.
struct DailyExchangeAnswer: View {
    let exchange: DailyQuestionExchange
    let partner: LineAuthor

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let firstWord = String(words.prefix { !$0.isWhitespace })
        let firstWidth = DailyNoteFont.widestWord(in: firstWord, font: DailyNoteFont.font(at: dynamicTypeSize))
        DailyNoteWords(unbroken: words) {
            AuthorLine(
                partner, text, spoken: exchange.spokenAnswer(partnerName: partner.name),
                textStyle: DailyNoteFont.style, scale: DailyNoteFont.avatarScale,
                // Such as a link.
                breaksFirstWord: firstWidth > DailyNoteFont.maxWidth
            )
        }
    }

    private var words: String { exchange.answer.words ?? exchange.answer.medium.label ?? "" }

    /// A symbol stands for a photo or a recording. Without any words it also gets its name. That and the
    /// sentence for an answer this phone can't open are the app's own words, so they are quieter.
    private var text: Text {
        let answer = exchange.answer
        let isTheirs = answer.words != nil && !answer.isUnavailable
        let words = Text(verbatim: words).foregroundStyle(isTheirs ? .paeoniaPaperInk : .paeoniaPaperInkSecondary)
        guard let symbol = answer.medium.symbol else { return words }
        return Text("\(Text(symbol).font(.body).foregroundStyle(.paeoniaPaperInkSecondary)) \(words)")
    }
}

/// The serif words on the note. The note gets as wide as their longest line.
struct DailyNoteWords<Words: View>: View {
    /// The words themselves, so that none of them breaks to make the lines even.
    var unbroken = ""
    @ViewBuilder let words: Words

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let font = DailyNoteFont.font(at: dynamicTypeSize)
        DailyNoteTextLayout(
            maxWidth: isLarge ? .infinity : DailyNoteFont.maxWidth, maxLines: isLarge ? 8 : 4,
            lineHeight: font.lineHeight + DailyNoteFont.lineSpacing,
            widestWord: DailyNoteFont.widestWord(in: unbroken, font: font)
        ) {
            words
                .font(.system(.title2, design: .serif))
                .lineSpacing(DailyNoteFont.lineSpacing)
                .foregroundStyle(.paeoniaPaperInk)
                .multilineTextAlignment(.center)
        }
    }
}

enum DailyNoteFont {
    static let style = UIFont.TextStyle.title2
    /// The avatar is as tall as the letters from top to bottom.
    static let avatarScale: CGFloat = 1.5
    static let lineSpacing: CGFloat = 3
    /// Below the accessibility text sizes, which take the width there is.
    static let maxWidth: CGFloat = 276

    static func font(at size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        return font.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 0) } ?? font
    }

    /// The avatar and the first word count as one, so they stay together.
    static func widestWord(in words: String, font: UIFont) -> CGFloat {
        let avatar = font.capHeight * avatarScale + font.pointSize * 0.3
        return words.split(whereSeparator: \.isWhitespace).enumerated().map { index, word in
            let width = (String(word) as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
            return index == 0 ? avatar + width : width
        }.max() ?? 0
    }
}

private extension DailyQuestionExchange.Medium {
    var symbol: Image? {
        switch self {
        case .words: nil
        case .photo: Image(systemName: "photo")
        case .voice: Image(systemName: "waveform")
        case .video: Image(systemName: "video")
        }
    }
}

extension DailyQuestionExchange {
    /// VoiceOver says who answered what, where the note has an avatar.
    func spokenAnswer(partnerName: String) -> String {
        DailyExchangeSpeech.joining([
            String(localized: .dailyPromptCardAnswerA11Y(partnerName, shortPrompt, answer.text)),
            partnerReaction.map { String(localized: .dailyPromptCardPartnerReacted($0)) },
        ])
    }
}

enum DailyExchangeSpeech {
    /// Sentences for VoiceOver. What a person wrote may already end in a full stop.
    static func joining(_ sentences: [String?]) -> String {
        sentences.compactMap(\.self).reduce("") { spoken, sentence in
            guard let last = spoken.last else { return sentence }
            return spoken + (last.isPunctuation ? " " : ". ") + sentence
        }
    }
}

extension View {
    /// Asks for the partner's newest reaction whenever the note comes into view.
    func refreshesExchange(_ exchange: DailyQuestionExchange?, with model: DailyReplyModel?) -> some View {
        modifier(DailyExchangeRefreshing(answerID: exchange?.answerID, model: model))
    }

    /// Touch and hold hides the words until the next question, for a person who knows that today's
    /// answer is private. It adds nothing to the screen.
    func hidesExchangeOnHold(_ exchange: DailyQuestionExchange?, tilt: Double) -> some View {
        modifier(DailyExchangeHiding(isOffered: exchange != nil, tilt: tilt))
    }
}

private struct DailyExchangeRefreshing: ViewModifier {
    let answerID: UUID?
    let model: DailyReplyModel?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: scenePhase == .active ? answerID : nil) {
            guard scenePhase == .active, answerID != nil else { return }
            await model?.refresh()
        }
    }
}

private struct DailyExchangeHiding: ViewModifier {
    let isOffered: Bool
    let tilt: Double
    @Environment(DailyReplyModel.self) private var reply: DailyReplyModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentShape(
                .contextMenuPreview,
                RoundedRectangle(cornerRadius: DailyNotePaper.cornerRadius, style: .continuous).rotation(.degrees(tilt))
            )
            .contextMenu {
                if isOffered {
                    Button {
                        withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange) {
                            reply?.hideUntilTomorrow()
                        }
                    } label: {
                        Label(.dailyPromptCardHideAction, systemImage: "eye.slash")
                    }
                }
            }
    }
}
