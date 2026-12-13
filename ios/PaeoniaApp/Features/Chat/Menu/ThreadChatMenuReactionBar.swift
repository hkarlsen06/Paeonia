import SwiftUI
import UIKit

/// The emoji above the held row, the person's own reaction marked, then a button that opens
/// the emoji keyboard so any emoji can be picked.
struct ThreadChatMenuReactionBar: View {
    let reactions: ThreadChatMenuContent.Reactions
    @Binding var isSearching: Bool
    let onPick: (String) -> Void

    /// The own reaction comes first when the offered emoji leave it out, so it can be taken back.
    private var emojis: [String] {
        guard let current = reactions.current, !reactions.emojis.contains(current) else { return reactions.emojis }
        return [current] + reactions.emojis
    }

    var body: some View {
        // Scrolls sideways when the emoji are wider than the window, as at the largest text sizes.
        ViewThatFits(in: .horizontal) {
            buttons
            ScrollView(.horizontal) { buttons }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background {
            ThreadChatEmojiField(isActive: $isSearching, onPick: onPick)
                .frame(width: 1, height: 1)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .background(.paeoniaSurfacePrimary, in: Capsule(style: .continuous))
    }

    private var buttons: some View {
        let target = PaeoniaSpacing.compactButtonHeight
        return HStack(spacing: 0) {
            ForEach(emojis, id: \.self) { emoji in
                let isCurrent = emoji == reactions.current
                Button { onPick(emoji) } label: {
                    Text(verbatim: emoji)
                        .font(.title3)
                        .padding(PaeoniaSpacing.space4)
                        .background {
                            if isCurrent {
                                Circle()
                                    .fill(ThreadChatBubbleMetrics.outgoing)
                                    .strokeBorder(.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                            }
                        }
                        .frame(minWidth: target, minHeight: target)
                        .contentShape(.rect)
                }
                .buttonStyle(.paeoniaPressableIcon)
                .accessibilityLabel(Text(isCurrent ? .reactionsRemove : .reactionsAdd(emoji)))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
            Button { isSearching = true } label: {
                Image(systemName: "face.smiling")
                    .imageScale(.large)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(.rect)
            }
            .buttonStyle(.paeoniaPressableIcon)
            .accessibilityLabel(Text(.chatMenuMoreEmoji))
        }
        .padding(.horizontal, PaeoniaSpacing.space8)
        .padding(.vertical, PaeoniaSpacing.space4)
        .fixedSize()
    }
}

/// A hidden text field that opens the keyboard on its emoji page while `isActive`, and hands
/// over the first emoji typed into it. Ported from exyte/Chat's `EmojiTextField`.
private struct ThreadChatEmojiField: UIViewRepresentable {
    @Binding var isActive: Bool
    let onPick: (String) -> Void

    func makeUIView(context: Context) -> EmojiTextField {
        let field = EmojiTextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: EmojiTextField, context: Context) {
        context.coordinator.parent = self
        if isActive, !field.isFirstResponder {
            field.becomeFirstResponder()
        } else if !isActive, field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ThreadChatEmojiField

        init(parent: ThreadChatEmojiField) {
            self.parent = parent
        }

        // The keyboard closing on its own returns the menu to its actions.
        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isActive { parent.isActive = false }
        }

        @objc func textChanged(_ textField: UITextField) {
            let picked = textField.text.map { String($0.suffix(1)) }
            textField.text = ""
            guard let emoji = picked.flatMap(ReactionPalette.normalized) else { return }
            parent.onPick(emoji)
        }
    }

    final class EmojiTextField: UITextField {
        // Together with `textInputMode`, opens the keyboard on its emoji page (from exyte/Chat).
        override var textInputContextIdentifier: String? { "" }

        override var textInputMode: UITextInputMode? {
            guard let emoji = UITextInputMode.activeInputModes.first(where: { $0.primaryLanguage == "emoji" }) else {
                return super.textInputMode
            }
            // exyte/Chat found the emoji page does not open without this.
            keyboardType = .default
            return emoji
        }
    }
}
