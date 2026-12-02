import SwiftUI

extension ThreadChatMessageRow {
    /// How far a bubble sits in from its side of the row. The long-press menu lines up with it.
    static func bubbleInset(isCurrentUser: Bool, partnerAvatar: AvatarDecoration) -> CGFloat {
        guard !isCurrentUser else { return PaeoniaSpacing.space12 }
        return PaeoniaSpacing.space12 + avatarColumnWidth(partnerAvatar) + PaeoniaSpacing.space8
    }

    /// The partner's avatar column, wider when a decoration reaches past the photo.
    static func avatarColumnWidth(_ partnerAvatar: AvatarDecoration) -> CGFloat {
        avatarSize * (1 + 2 * partnerAvatar.outset)
    }
}
