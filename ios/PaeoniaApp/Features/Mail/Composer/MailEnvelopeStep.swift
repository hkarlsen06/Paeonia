import SwiftUI

/// Where a letter starts, with the envelope: an ordinary one, or one of the moments
/// the partner opens it at. Tapping one goes on to the cards, except for the author's own line.
struct MailEnvelopeStep: View {
    /// Nil until the author picked, and `.some(nil)` for an ordinary letter.
    let picked: LetterOccasion??
    let partnerName: String
    /// The partner's app is too old for the moments, so only an ordinary letter can be picked.
    let partnerNeedsUpdate: Bool
    let isWriting: FocusState<Bool>.Binding
    let onPick: (LetterOccasion?) -> Void
    /// The author's own line, which stays on this page while they write it.
    let onWrite: (LetterOccasion) -> Void

    @State private var ownLine = String(localized: .mailOccasionOwnStart)
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 76
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var occasion: LetterOccasion? { picked.flatMap(\.self) }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
            // On top, so the keyboard and the button over it never cover it.
            if occasion?.isOwn == true, !partnerNeedsUpdate {
                MailOccasionField(line: $ownLine, isWriting: isWriting) { onWrite(.own($0)) }
                    .paeoniaMarginOffset()
            }
            ordinary
                .paeoniaMarginOffset()
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(.mailDeliveryOpenWhenTitle(partnerName))
                        .font(PaeoniaTypography.sectionTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(.mailDeliveryOpenWhenDetail(partnerName))
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                if partnerNeedsUpdate { MailPartnerNeedsUpdate(partnerName: partnerName) }
                Group {
                    moments
                    if occasion?.isOwn != true { ownWords }
                }
                .paeoniaMarginOffset()
                .disabled(partnerNeedsUpdate)
                .opacity(partnerNeedsUpdate ? 0.5 : 1)
            }
        }
        .onAppear {
            if case let .own(line) = occasion, occasion?.isWritten == true { ownLine = line }
        }
    }

    private var ordinary: some View {
        choice(isSelected: picked == .some(nil)) {
            onPick(nil)
        } label: {
            // Beside the envelope, the largest text gets one word on each line.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
                : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
            layout {
                MailSealedEnvelope(width: min(envelopeWidth, 120))
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(.mailEnvelopeOrdinaryTitle)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                    Text(.mailEnvelopeOrdinaryDetail)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("mail.envelope.ordinary")
    }

    private var moments: some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Grid(horizontalSpacing: PaeoniaSpacing.space12, verticalSpacing: PaeoniaSpacing.space12) {
            ForEach(Array(stride(from: 0, to: LetterOccasion.suggested.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(LetterOccasion.suggested[start..<start + columns], id: \.self) { suggestion in
                        choice(isSelected: occasion == suggestion) {
                            onPick(suggestion)
                        } label: {
                            VStack(spacing: PaeoniaSpacing.space12) {
                                MailSealedEnvelope(width: min(envelopeWidth, 120), isForLater: true)
                                Text(verbatim: suggestion.text)
                                    .font(.system(.body, design: .serif))
                                    .foregroundStyle(.paeoniaTextPrimary)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                    }
                }
            }
        }
    }

    private var ownWords: some View {
        choice(isSelected: false) {
            onWrite(.own(ownLine))
            isWriting.wrappedValue = true
        } label: {
            Text(.mailOccasionOwn)
                .font(.system(.body, design: .serif))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("mail.occasion.own")
    }

    private func choice(
        isSelected: Bool, pick: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        Button {
            if !isSelected { PaeoniaHaptics.selection() }
            pick()
        } label: {
            label()
                .padding(PaeoniaSpacing.space16)
                .letterChoice(selected: isSelected)
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The envelope the author picked, kept in sight while they pick a card, write and add a photo.
struct MailPickedEnvelope: View {
    let occasion: LetterOccasion?
    /// The partner's name while their app is too old for this envelope, and nil otherwise.
    let needsUpdateBy: String?
    let onChange: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            change
            if let needsUpdateBy, occasion != nil { MailPartnerNeedsUpdate(partnerName: needsUpdateBy) }
        }
    }

    /// An envelope this phone can't read has an empty line until its author writes it again.
    private var line: String {
        guard let occasion else { return String(localized: .mailEnvelopeOrdinaryTitle) }
        return occasion.text.isEmpty ? String(localized: .mailOccasionUnreadable) : occasion.text
    }

    private var change: some View {
        Button(action: onChange) {
            HStack(spacing: PaeoniaSpacing.space12) {
                // The largest text needs the whole width for the line.
                if !dynamicTypeSize.isAccessibilitySize {
                    MailSealedEnvelope(width: min(envelopeWidth, 72), isForLater: occasion != nil)
                }
                Text(verbatim: line)
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "pencil")
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityHint(Text(.mailEnvelopeChange))
        .accessibilityIdentifier("mail.envelope.picked")
    }
}

/// Why an "Open when" letter can't be sent yet.
private struct MailPartnerNeedsUpdate: View {
    let partnerName: String

    var body: some View {
        Text(.mailEnvelopePartnerNeedsUpdate(partnerName))
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaOrnament)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("mail.envelope.partnerNeedsUpdate")
    }
}
