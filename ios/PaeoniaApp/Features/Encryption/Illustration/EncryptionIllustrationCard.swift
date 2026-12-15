import SwiftUI

struct EncryptionIllustrationCard: View {
    static let resultID = "illustrationResult"

    let example: EncryptionIllustration
    let outcome: EncryptionIllustration.Outcome?

    @Environment(\.dynamicTypeSize) private var typeSize

    // The bundled peony is 192 pixels wide at full resolution.
    private static let thumbnailWidth: CGFloat = 64

    var body: some View {
        PaeoniaCard(surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                message(example.sample, opened: false)
                Divider()
                inTransit
                Divider()
                result.id(Self.resultID)
            }
        }
    }

    @ViewBuilder private var result: some View {
        switch outcome {
        case nil:
            status(.encryptionIllustrationWaiting, symbol: "key")
                .accessibilityIdentifier("encryption.illustration.waiting")
        case let .opened(sample):
            message(sample, opened: true)
        case .rejected:
            status(.encryptionIllustrationRejected, symbol: "key.slash")
                .accessibilityIdentifier("encryption.illustration.rejected")
        }
    }

    private var layout: AnyLayout {
        if typeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
        } else {
            AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        }
    }

    private func message(_ sample: EncryptionIllustration.Sample, opened: Bool) -> some View {
        layout {
            if let image = UIImage(data: sample.photo) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.thumbnailWidth)
                    .accessibilityLabel(Text(.encryptionIllustrationFlower))
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(opened ? .encryptionIllustrationOpened : .encryptionIllustrationSender)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(opened ? Color.paeoniaSuccess : .paeoniaTextSecondary)
                    .accessibilityIdentifier(
                        opened ? "encryption.illustration.opened" : "encryption.illustration.sender"
                    )
                Text(verbatim: sample.note)
                    .font(PaeoniaTypography.illustratedTitle)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var inTransit: some View {
        let noteSize = Int64(example.packet.note.utf8.count).formatted(.byteCount(style: .file))
        let photoSize = Int64(example.packet.photo.reference.byteSize).formatted(.byteCount(style: .file))
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(.encryptionIllustrationInTransit)
                    .font(PaeoniaTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(.encryptionIllustrationMetadata)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            excerpt(.encryptionIllustrationMessageSize(noteSize), bytes: example.noteExcerpt)
            excerpt(.encryptionIllustrationImageSize(photoSize), bytes: example.photoExcerpt)
        }
    }

    private func excerpt(_ label: LocalizedStringResource, bytes: String) -> some View {
        let text = Text(verbatim: "\(bytes)…")
            .font(PaeoniaTypography.caption.monospaced())
            .foregroundStyle(.paeoniaTextSecondary)
            .accessibilityHidden(true)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                Text(label)
                Spacer(minLength: 0)
                text
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(label)
                text
            }
        }
        .font(PaeoniaTypography.caption.weight(.medium))
    }

    private func status(_ title: LocalizedStringResource, symbol: String) -> some View {
        layout {
            Image(systemName: symbol)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaOrnament)
                .frame(width: typeSize.isAccessibilitySize ? nil : Self.thumbnailWidth)
                .accessibilityHidden(true)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: Self.thumbnailWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
