import SwiftUI

/// The field somebody types a search in, with the button that closes Search beside it.
///
/// The system's search bar opens under a title and a close button of the sheet's own, and swaps them
/// for another close button when the field takes focus, so everything below it jumped each time
/// Search opened. This row is the same from the first frame, and its button closes Search in one tap.
struct SearchField: View {
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    let onClose: () -> Void

    @Environment(\.callBubbleSource) private var overlay

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            field
            if overlay?.toolbarAvatarEdge != nil { PresenceToolbarSlot() }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
            }
            .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
            .accessibilityLabel(Text(.commonClose))
            .accessibilityIdentifier("search.close")
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
    }

    private var field: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
            TextField(text: $text, prompt: Text(verbatim: "")) {
                Text(.searchTitle)
            }
            .focused(isFocused)
            .submitLabel(.search)
            // The field's own prompt is cut off where the partner's avatar leaves it too little room.
            .overlay(alignment: .leading) { if text.isEmpty { prompt } }
            .accessibilityHint(Text(.searchPrompt))
            .padding(.leading, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .accessibilityAddTraits(.isSearchField)
            .accessibilityIdentifier("search.field")
            if text.isEmpty {
                Color.clear.frame(width: PaeoniaSpacing.space12, height: 0)
            } else {
                clearButton
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.leading, PaeoniaSpacing.space12)
        .paeoniaGlassEffect(.regular.interactive(), in: Capsule())
    }

    private var prompt: some View {
        Text(.searchPrompt)
            .foregroundStyle(.paeoniaTextSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var clearButton: some View {
        Button { text = "" } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.searchClear))
        .accessibilityIdentifier("search.clear")
    }
}
