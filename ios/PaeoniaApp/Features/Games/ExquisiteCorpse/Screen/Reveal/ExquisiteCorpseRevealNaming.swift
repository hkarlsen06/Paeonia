import SwiftUI

/// Under the reveal title, while the creature has no name. The partner who drew
/// the feet gets a centered serif field with a counter, and Continue waits for a
/// name. The other partner reads that the partner will name it.
struct ExquisiteCorpseRevealNaming: View {
    let naming: ExquisiteCorpseNaming
    let partnerName: String
    @Binding var draft: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        switch naming {
        case .named:
            EmptyView()
        case .mine:
            ExquisiteCorpseNameField(draft: $draft, isFocused: isFocused)
        case .partners:
            Text(.exquisiteCorpseRevealPartnerNames(partnerName))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("corpse.reveal.partnerNames")
        }
    }
}

/// The name field, built like the Story Chain title field
/// (`StoryChainNamingBottom`): one centered serif line, a rule under it that
/// takes the accent color while the field is focused, and a counter.
private struct ExquisiteCorpseNameField: View {
    @Binding var draft: String
    var isFocused: FocusState<Bool>.Binding

    @State private var ruleColor = Color.paeoniaBorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let nameFont = Font.system(.title2, design: .serif, weight: .regular)

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            PaeoniaMultilineTextField(
                text: $draft,
                label: .exquisiteCorpseRevealNameA11Y,
                prompt: Text(.exquisiteCorpseRevealNamePlaceholder).foregroundStyle(.paeoniaTextTertiary),
                // A name is one line, so Return puts the keyboard away.
                onReturn: { isFocused.wrappedValue = false }
            )
            .textFieldStyle(.plain)
            .autocorrectionDisabled(false)
            .font(Self.nameFont)
            .multilineTextAlignment(.center)
            .foregroundStyle(.paeoniaTextPrimary)
            .tint(.paeoniaAccentPrimary)
            .lineLimit(1...2)
            .submitLabel(.done)
            .focused(isFocused)
            .accessibilityIdentifier("corpse.reveal.nameField")

            Rectangle()
                .fill(ruleColor)
                .frame(height: PaeoniaRadius.strokeDefault)
                .accessibilityHidden(true)

            counter
        }
        .frame(maxWidth: .infinity)
        .onChange(of: isFocused.wrappedValue) { _, focused in
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                ruleColor = focused ? .paeoniaAccentPrimary : .paeoniaBorder
            }
        }
    }

    private var counter: some View {
        let length = GameText.length(draft)
        let limit = GameText.maxTitleLength
        return HStack(spacing: PaeoniaSpacing.space4) {
            if length > limit {
                Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
            }
            Text(verbatim: "\(length)/\(limit)")
        }
        .font(PaeoniaTypography.caption.monospacedDigit())
        .foregroundStyle(length > limit ? .paeoniaErrorText : .paeoniaTextTertiary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.exquisiteCorpseRevealNameCountA11Y(length, limit)))
    }
}
