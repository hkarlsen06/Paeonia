import SwiftUI

/// What would leave the phone: the sealed note and photo as Paeonia's servers would
/// hold them. Each square is one real encrypted byte, and the text is the start of
/// the real ciphertext. Only the kind and the size read.
struct EncryptionIllustrationWire: View {
    /// Nil draws a stand-in at least as tall as a real example, to keep the box's room.
    let example: EncryptionIllustration?

    /// Fills both lines of an excerpt, like the longest ciphertext would.
    private static let standIn = String(repeating: "A", count: 120)

    @ScaledMetric(relativeTo: .body) private var tileSide: CGFloat = 52
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Label {
                Text(.encryptionIllustrationInTransit)
            } icon: {
                Image(systemName: "eye")
            }
            .paeoniaEyebrowStyle()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .paeoniaLabelInset(over: PaeoniaRadius.radius20)

            VStack(spacing: 0) {
                item(
                    .encryptionIllustrationImageSize(size(example?.packet.photo.reference.byteSize ?? 999_000)),
                    bytes: example?.photoCipher ?? Data(), excerpt: example?.photoExcerpt ?? Self.standIn
                )
                Divider()
                    .padding(.leading, PaeoniaSpacing.space16)
                item(
                    .encryptionIllustrationMessageSize(size(example?.packet.note.utf8.count ?? 999_000)),
                    bytes: example?.noteCipher ?? Data(), excerpt: example?.noteExcerpt ?? Self.standIn
                )
            }
            .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20, style: .continuous))

            Text(.encryptionIllustrationMetadata)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .paeoniaLabelInset(over: PaeoniaRadius.radius20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.illustration.wire")
    }

    private func size(_ bytes: some BinaryInteger) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }

    /// At accessibility sizes the tile stands above its text, which then has the
    /// row's whole width.
    private func item(_ label: LocalizedStringResource, bytes: Data, excerpt: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space12))
        return layout {
            EncryptionByteMosaic(bytes: bytes, columns: Self.columns(for: bytes.count))
                .frame(width: min(tileSide, 72), height: min(tileSide, 72))
                .padding(PaeoniaSpacing.space4)
                .background(
                    .paeoniaBackgroundPrimary, in: .rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                )
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(label)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(verbatim: "\(excerpt)…")
                    .font(PaeoniaTypography.caption.monospaced())
                    .foregroundStyle(.paeoniaOrnament)
                    .lineLimit(2)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(PaeoniaSpacing.space12)
        .accessibilityElement(children: .combine)
    }

    /// A square grid for the photo's bytes, and as square as it gets for the note's.
    private static func columns(for count: Int) -> Int {
        max(1, Int(Double(count).squareRoot().rounded(.up)))
    }
}
