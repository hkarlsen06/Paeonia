import SwiftUI

/// The letter itself: its card, who it is from or to, the note and the photo.
struct MailLetterPage: View {
    let letter: Letter
    let people: MailPeople
    var isFocused: AccessibilityFocusState<Bool>.Binding

    @ScaledMetric(relativeTo: .title) private var artWidth: CGFloat = 76
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if DEBUG
    @Environment(\.encryptionAccountPreview) private var encryptionPreview
    #endif

    var body: some View {
        PaeoniaCard(padding: PaeoniaSpacing.space20, surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
                header
                if letter.unreadable == true {
                    unavailable
                } else if let body = letter.body {
                    Text(verbatim: body)
                        .font(.system(.title3, design: .serif))
                        .lineSpacing(PaeoniaSpacing.space4)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("mail.reader.body")
                }
                if let mediaAssetID = letter.mediaAssetID {
                    MailLetterPhoto(
                        mediaAssetID: mediaAssetID,
                        context: .init(.letter, parentID: letter.id, authorID: letter.authorUserID)
                    )
                }
                if isOwn {
                    Text(verbatim: letter.sentStatus(partnerName: people.partnerName))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Side by side, or stacked at the accessibility text sizes so the name keeps its width.
    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        return layout {
            if let templateKey = letter.templateKey {
                Image(LetterTemplate(templateKey).art)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: min(artWidth, 160), height: min(artWidth, 160))
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                if let line = letter.envelopeLine {
                    Text(verbatim: line)
                        .font(.system(.subheadline, design: .serif))
                        .foregroundStyle(.paeoniaOrnament)
                }
                Text(isOwn ? .mailReaderTo(people.partnerName) : .mailReaderFrom(people.partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(isFocused)
                if let createdAt = letter.createdAt {
                    Text(.mailReaderWritten(createdAt.formatted(date: .long, time: .shortened)))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.mailLetterUnavailableHere)
                .accessibilityIdentifier("mail.reader.unavailable")
            if canAskForHistory {
                Text(.mailLetterAskForHistory)
                    .accessibilityIdentifier("mail.reader.askForHistory")
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Asking doesn't help with a letter this person wrote until the partner opens it.
    private var canAskForHistory: Bool {
        guard letter.state == .opened else { return false }
        #if DEBUG
        if let encryptionPreview { return encryptionPreview.canAskForEarlierHistory }
        #endif
        return EncryptionAccess.shared.state.canAskForEarlierHistory
    }

    private var isOwn: Bool {
        letter.authorUserID == people.currentUserID
    }
}
