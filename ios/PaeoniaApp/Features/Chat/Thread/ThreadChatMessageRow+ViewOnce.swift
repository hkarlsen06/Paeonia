import SwiftUI

extension ThreadChatMessageRow {
    // MARK: - View once

    func viewOncePayload(_ message: ThreadChatMessage) -> some View {
        ThreadChatViewOnceCard(
            message: message, isCurrentUser: isCurrentUser, fill: bubbleFill, shape: bubbleShape,
            isInMenu: isInMenu, onOpen: { onOpenViewOnce(message) }
        )
        .frameGetterIfNeeded(messageFrame)
    }

    /// Who kept a message sent to view once, and the partner's screenshot of it.
    @ViewBuilder
    var viewOnceNotes: some View {
        if let message = row.message, !message.isDeleted, ThreadChatViewOnceNotes.hasNotes(message) {
            ThreadChatViewOnceNotes(
                message: message, currentUserID: participants.currentUserID, partnerName: participants.partnerName
            )
        }
    }
}
