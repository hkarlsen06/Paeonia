import SwiftUI

/// Writes on the paper itself, without a frame of its own.
struct LetterEditor: View {
    @Binding var text: String
    let partnerName: String
    let identifier: String
    @FocusState.Binding var isFocused: Bool

    /// The room a text view keeps around its words.
    static let inset = CGSize(width: 5, height: 8)

    var body: some View {
        TextEditor(text: $text)
            .focused($isFocused)
            .font(.letter)
            .foregroundStyle(.paeoniaPaperInk)
            .tint(.paeoniaPaperInkSecondary)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .accessibilityLabel(Text(.mailComposerNotePlaceholder(partnerName)))
            .accessibilityIdentifier(identifier)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(.mailComposerNotePlaceholder(partnerName))
                        .font(.letter)
                        .foregroundStyle(.paeoniaPaperHint)
                        .padding(.vertical, Self.inset.height)
                        .padding(.horizontal, Self.inset.width)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension Font {
    /// The words of a letter.
    static let letter = Font.system(.title3, design: .serif)
}
