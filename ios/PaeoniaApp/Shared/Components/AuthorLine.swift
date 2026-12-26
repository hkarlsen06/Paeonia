import SwiftUI

/// Who wrote or drew something, as the person using the app sees them.
nonisolated struct LineAuthor: Hashable, Sendable {
    let isCurrentUser: Bool
    /// Gives the avatar its initial when there is no photo.
    let name: String
    let photoAssetID: UUID?
}

nonisolated extension DailyChallengeParticipants {
    func author(isCurrentUser: Bool) -> LineAuthor {
        isCurrentUser
            ? LineAuthor(
                isCurrentUser: true, name: currentDisplayName ?? String(localized: .chatsCoupleChatYou),
                photoAssetID: currentProfilePhotoAssetID)
            : LineAuthor(isCurrentUser: false, name: partnerName, photoAssetID: partnerProfilePhotoAssetID)
    }
}

extension StoryPeople {
    func author(isCurrentUser: Bool) -> LineAuthor {
        isCurrentUser
            ? LineAuthor(isCurrentUser: true, name: currentName, photoAssetID: currentPhotoAssetID)
            : LineAuthor(isCurrentUser: false, name: partnerName, photoAssetID: partnerPhotoAssetID)
    }
}

/// A line somebody wrote, with their avatar as its first character instead of "You" or a name.
/// The avatar is a little taller than a capital letter and sits in the text, so the words wrap
/// under it, shorten and grow as if it were a letter.
///
/// Set the font on this view and pass its text style, so the avatar gets the letters' height.
struct AuthorLine: View {
    let author: LineAuthor
    let words: Text
    /// What VoiceOver reads for the whole line, with "You" or the name in words.
    let spoken: String
    let textStyle: UIFont.TextStyle
    /// The avatar's diameter as a share of a capital letter's height.
    let scale: CGFloat
    /// How much bigger than the text style the letters are.
    let fontScale: CGFloat
    /// Breaks a first word that is too long for a line, instead of leaving the avatar alone on one.
    let breaksFirstWord: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        _ author: LineAuthor, _ words: Text, spoken: String, textStyle: UIFont.TextStyle = .body,
        scale: CGFloat = 1.25, fontScale: CGFloat = 1, breaksFirstWord: Bool = false
    ) {
        self.author = author
        self.words = words
        self.spoken = spoken
        self.textStyle = textStyle
        self.scale = scale
        self.fontScale = fontScale
        self.breaksFirstWord = breaksFirstWord
    }

    private struct AvatarSpace: TextAttribute {}

    private var capitalHeight: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traits).capHeight * fontScale
    }

    var body: some View {
        let height = capitalHeight
        let size = (height * scale).rounded()
        // An empty picture keeps the avatar's place in the text. It is no taller than a capital
        // letter, so the line keeps its height.
        let space = Text(Image(size: CGSize(width: size, height: height)) { _ in }).customAttribute(AvatarSpace())
        Text("\(space)\(breaksFirstWord ? "\u{A0}" : " ")\(words)")
            .accessibilityLabel(Text(verbatim: spoken))
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    if let text = layouts.first, let place = Self.avatarPlace(in: text.layout) {
                        let origin = proxy[text.origin]
                        AuthorLineAvatar(author: author, size: size)
                            .position(
                                x: origin.x + place.origin.x + place.width / 2,
                                y: origin.y + place.origin.y - height / 2
                            )
                    }
                }
                .accessibilityHidden(true)
            }
    }

    private static func avatarPlace(in layout: Text.Layout) -> Text.Layout.TypographicBounds? {
        for line in layout {
            for run in line where run[AvatarSpace.self] != nil { return run.typographicBounds }
        }
        return nil
    }
}

/// The photo or the initial at a letter's size. It leaves out the person's decoration, which
/// would cover the text around it.
struct AuthorLineAvatar: View {
    let author: LineAuthor
    let size: CGFloat

    private var tint: Color { author.isCurrentUser ? .paeoniaMe : .paeoniaPartner }

    var body: some View {
        if author.photoAssetID != nil {
            // Drawn at twice the size, so the ring gets half as thick.
            PaeoniaProfilePhotoAvatar(mediaAssetID: author.photoAssetID, name: author.name, tint: tint, size: size * 2)
                .scaleEffect(0.5)
                .frame(width: size, height: size)
                // A new author gets a new avatar, so their photo is there in the first frame.
                .id(author)
        } else {
            Circle()
                .fill(tint)
                .overlay {
                    Text(verbatim: String(PaeoniaProfilePhotoAvatar.initials(for: author.name).prefix(1)))
                        .font(.system(size: size * 0.66, weight: .bold, design: .rounded))
                        .foregroundStyle(.paeoniaTextInverse)
                }
                .frame(width: size, height: size)
        }
    }
}
