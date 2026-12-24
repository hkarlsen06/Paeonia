import SwiftUI
import UIKit

/// The sentence on the paper, as one text. The person's words go on right after the beginning, on
/// the same line. The beginning can't be changed or selected, but the keyboard and VoiceOver read
/// it with the rest, so words are suggested and capitalized as in the middle of a sentence.
struct WaitingLetterField: UIViewRepresentable {
    /// Nil when the person writes the whole sentence.
    let beginning: String?
    let words: String
    let label: String
    /// Stands after the beginning until there is a word.
    let placeholder: String
    let minHeight: CGFloat
    let pen: WaitingLetterPen
    /// Takes what was typed and returns what the paper holds.
    let onWrite: (String) -> String
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WaitingLetterTextView {
        // Without a text container of our own, the text view lays out with TextKit 2.
        let view = WaitingLetterTextView(frame: .zero, textContainer: nil)
        view.delegate = context.coordinator
        pen.view = view
        return view
    }

    func updateUIView(_ view: WaitingLetterTextView, context: Context) {
        context.coordinator.field = self
        view.accessibilityLabel = label
        view.placeholder.text = placeholder
        view.write(in: Self.attributes(context.environment.dynamicTypeSize))
        // An input method that is still composing keeps its text until it is done.
        guard view.markedTextRange == nil, view.beginning != beginning || view.words != words else { return }
        guard context.transaction.animation != nil else {
            view.show(beginning, words)
            return
        }
        UIView.transition(
            with: view, duration: PaeoniaMotion.motionDefault,
            options: [.transitionCrossDissolve, .allowUserInteraction]
        ) { view.show(beginning, words) }
    }

    static func dismantleUIView(_ view: WaitingLetterTextView, coordinator _: Coordinator) {
        view.delegate = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiView: WaitingLetterTextView, context _: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        // The whole paper takes taps, not only the lines on it.
        return CGSize(width: width, height: max(height, minHeight))
    }

    private static func attributes(_ size: DynamicTypeSize) -> [NSAttributedString.Key: Any] {
        let plain = UIFont.systemFont(ofSize: 24).fontDescriptor
        let font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: UIFont(descriptor: plain.withDesign(.serif) ?? plain, size: 24),
            // Longer words than this fits on a line would break in the middle.
            maximumPointSize: 46,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        return [.font: font, .foregroundColor: UIColor(Color.paeoniaTextInverse), .paragraphStyle: paragraph]
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var field: WaitingLetterField

        init(_ field: WaitingLetterField) { self.field = field }

        func textView(
            _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String
        ) -> Bool {
            guard let view = textView as? WaitingLetterTextView else { return true }
            if text == "\n" {
                view.resignFirstResponder()
                return false
            }
            guard ranges.contains(where: { $0.rangeValue.location < view.locked }) else { return true }
            // Deleting a whole word can reach the space before it, which belongs to the beginning.
            for range in ranges.map(\.rangeValue) where range.upperBound > view.locked {
                view.replaceWords(NSRange(location: view.locked, length: range.upperBound - view.locked), with: text)
            }
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let view = textView as? WaitingLetterTextView else { return }
            guard view.hasBeginning else {
                view.show(view.beginning, field.words)
                return
            }
            let typed = view.words
            let kept = field.onWrite(typed)
            if view.markedTextRange == nil, typed != kept {
                // Too long, so the end of what was just written goes.
                let caret = view.selectedRange.location - (typed.utf16.count - kept.utf16.count)
                view.show(view.beginning, kept)
                view.selectedRange = NSRange(location: max(view.locked, caret), length: 0)
            }
            view.setNeedsLayout()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let view = textView as? WaitingLetterTextView, view.markedTextRange == nil,
                  view.selectedRange.location < view.locked else { return }
            let end = max(view.selectedRange.upperBound, view.locked)
            view.selectedRange = NSRange(location: view.locked, length: end - view.locked)
        }

        func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
            // A keyboard in another language than the app's would underline the beginning as misspelled.
            let keyboard = textView.textInputMode?.primaryLanguage.map(Locale.Language.init(identifier:))
            let app = Bundle.main.preferredLocalizations.first.map(Locale.Language.init(identifier:))
            textView.spellCheckingType = keyboard?.languageCode == app?.languageCode ? .default : .no
            return true
        }

        func textViewDidBeginEditing(_: UITextView) { field.onFocusChange(true) }

        func textViewDidEndEditing(_: UITextView) { field.onFocusChange(false) }
    }
}

/// The page's hold on the field.
final class WaitingLetterPen {
    fileprivate weak var view: WaitingLetterTextView?

    /// Puts the keyboard away. Its last correction goes into the sentence first.
    func putDown() { view?.resignFirstResponder() }

    /// The sentence as it lies on the paper, without the caret, for the paper that folds.
    func drawing() -> UIImage? {
        guard let view, let layout = view.textLayoutManager else { return nil }
        return UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            context.cgContext.translateBy(x: view.textContainerInset.left, y: view.textContainerInset.top)
            layout.enumerateTextLayoutFragments(from: nil, options: .ensuresLayout) { fragment in
                fragment.draw(at: fragment.layoutFragmentFrame.origin, in: context.cgContext)
                return true
            }
        }
    }
}

final class WaitingLetterTextView: UITextView {
    private(set) var beginning: String?
    fileprivate let placeholder = UILabel()
    private var style: [NSAttributedString.Key: Any] = [:]

    /// How much of the text belongs to the beginning, the space after it included.
    fileprivate var locked: Int { beginning.map { $0.utf16.count + 1 } ?? 0 }
    fileprivate var words: String { String(text.utf16.dropFirst(locked)) ?? "" }
    fileprivate var hasBeginning: Bool { beginning.map { text.hasPrefix($0 + " ") } ?? true }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        backgroundColor = .clear
        isScrollEnabled = false
        textContainerInset = UIEdgeInsets(
            top: PaeoniaSpacing.space20, left: PaeoniaSpacing.space20,
            bottom: PaeoniaSpacing.space20, right: PaeoniaSpacing.space20
        )
        self.textContainer.lineFragmentPadding = 0
        tintColor = UIColor(Color.paeoniaAccentPressed)
        returnKeyType = .done
        // Neither may rewrite or move the beginning.
        writingToolsBehavior = .none
        textDragInteraction?.isEnabled = false
        textDropInteraction.map(removeInteraction)
        accessibilityIdentifier = "waitingLetter.field"
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    fileprivate func write(in style: [NSAttributedString.Key: Any]) {
        guard style[.font] as? UIFont != self.style[.font] as? UIFont else { return }
        self.style = style
        placeholder.font = style[.font] as? UIFont
        placeholder.textColor = UIColor(Color.paeoniaTextInverse.paeoniaShade(.strong))
        if markedTextRange == nil { show(beginning, words) }
    }

    fileprivate func show(_ beginning: String?, _ words: String) {
        self.beginning = beginning
        attributedText = NSAttributedString(
            string: (beginning.map { $0 + " " } ?? "") + words, attributes: style
        )
        typingAttributes = style
        // An undo would bring back words that stood after another beginning.
        undoManager?.removeAllActions()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// Through the text view and not its storage, so an undo brings the words back.
    fileprivate func replaceWords(_ range: NSRange, with text: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let words = textRange(from: start, to: end) else { return }
        replace(words, withText: text)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.isHidden = !words.isEmpty || markedTextRange != nil
        guard !placeholder.isHidden else { return }
        placeholder.sizeToFit()
        let caret = caretRect(for: endOfDocument)
        let fits = caret.minX + placeholder.bounds.width <= bounds.width - textContainerInset.right
        placeholder.frame.origin = CGPoint(
            x: fits ? caret.minX : textContainerInset.left, y: fits ? caret.minY : caret.maxY
        )
    }
}
