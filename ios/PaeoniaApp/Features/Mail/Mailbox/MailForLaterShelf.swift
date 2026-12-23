import SwiftUI

/// The "Open when" letters this person has not opened, each an envelope with its moment. They
/// have no waiting edge and no count, since nothing here asks to be opened.
struct MailForLaterShelf: View {
    let letters: [Letter]
    let onOpen: (Letter) -> Void

    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 96
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.mailLaterTitle)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.leading, PaeoniaSpacing.space16)
                .accessibilityAddTraits(.isHeader)
            // In a list row, a Grid stretches its first row and pushes the rest past the row's edge.
            ForEach(Array(stride(from: 0, to: letters.count, by: columns)), id: \.self) { start in
                HStack(spacing: PaeoniaSpacing.space12) {
                    ForEach(letters[start..<min(start + columns, letters.count)], content: envelope)
                    if letters.count - start < columns {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func envelope(_ letter: Letter) -> some View {
        Button {
            onOpen(letter)
        } label: {
            PaeoniaCard(surface: .raised) {
                VStack(spacing: PaeoniaSpacing.space12) {
                    MailSealedEnvelope(width: min(envelopeWidth, 160), isForLater: true)
                    if let line = letter.envelopeLine {
                        Text(verbatim: line)
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(.paeoniaTextPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityIdentifier("mail.mailbox.forLater")
    }
}
