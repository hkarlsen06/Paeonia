import SwiftUI

/// A photo or video sent to view once, in the chat, while it is still one. It never shows the
/// picture. The partner taps it to open the viewer, and its file downloads as the row appears,
/// so it opens without waiting or a connection. The sender sees that it waits to be opened.
/// Once opened, or after 30 days unopened, it says so.
struct ThreadChatViewOnceCard: View {
    let message: ThreadChatMessage
    let isCurrentUser: Bool
    let fill: Color
    let shape: UnevenRoundedRectangle
    let onOpen: () -> Void
    /// The namespace the viewer zooms out of this card in. Nil leaves the viewer on its default
    /// transition.
    var zoomNamespace: Namespace.ID?

    var body: some View {
        // The source wraps both states, so the viewer still shrinks back into the card once it
        // reads "Opened" and stops being a button.
        Group {
            if canOpen {
                Button(action: onOpen) { content }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(.chatViewOnceOpenHint))
                    .accessibilityIdentifier("chat.viewOnce.open")
                    .task(id: attachment?.mediaAssetID) { await Self.download(attachment) }
            } else {
                content
                    .accessibilityElement(children: .combine)
            }
        }
        .zoomSource(message.id, in: zoomNamespace, cornerRadius: ThreadChatBubbleShape.radius)
    }

    private var canOpen: Bool {
        !isCurrentUser && message.viewOnce == .unopened && message.delivery == .sent && attachment != nil
    }

    private var attachment: ThreadChatAttachment? {
        message.attachments?.first
    }

    private var isVideo: Bool {
        attachment?.kind == .video
    }

    private var content: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 36, height: 36)
                .background(symbolFill, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PaeoniaTypography.body.weight(.semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                if let detail {
                    Text(detail)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, ThreadChatBubbleMetrics.horizontalInset)
        .padding(.vertical, PaeoniaSpacing.space12)
        .background(fill, in: shape)
        .overlay { shape.strokeBorder(Color.paeoniaAccentPrimary.opacity(canOpen ? 0.5 : 0.2), lineWidth: 1) }
        .contentShape(shape)
    }

    private var symbol: String {
        switch message.viewOnce {
        case .opened: "eye"
        case .expired: "clock"
        case .unopened, nil: isVideo ? "video.fill" : "photo.fill"
        }
    }

    /// Opened and expired ones are spent, so their symbol goes quiet.
    private var isSpent: Bool {
        message.viewOnce == .opened || message.viewOnce == .expired
    }

    private var symbolColor: Color {
        if canOpen { return .white }
        return isSpent ? .paeoniaTextSecondary : .paeoniaAccentPrimary
    }

    private var symbolFill: Color {
        if canOpen { return .paeoniaAccentPrimary }
        return isSpent ? Color.paeoniaTextPrimary.opacity(0.08) : Color.paeoniaAccentPrimary.opacity(0.14)
    }

    private var title: LocalizedStringResource {
        switch message.viewOnce {
        case .opened: .chatViewOnceOpened
        case .expired: .chatViewOnceExpired
        case .unopened, nil: isVideo ? .chatViewOnceVideo : .chatViewOncePhoto
        }
    }

    private var detail: LocalizedStringResource? {
        guard message.viewOnce == .unopened else { return nil }
        if canOpen { return .chatViewOnceTapToView }
        // While it sends, the line under the bubble says so.
        return isCurrentUser && message.delivery == .sent ? .chatViewOnceNotOpenedYet : nil
    }

    /// Fetches the file into this phone's cache, where the viewer finds it.
    @concurrent
    private nonisolated static func download(_ attachment: ThreadChatAttachment?) async {
        guard let attachment, attachment.mediaAssetID != nil else { return }
        if attachment.kind == .video {
            _ = try? await ThreadChatAttachmentLayout.videoFile(of: attachment, priority: .playback)
        } else {
            _ = await ThreadChatAttachmentLayout.imageData(of: attachment)
        }
    }
}

/// The small lines under a message that was sent to view once: who kept it, and that the
/// partner took a screenshot while it was open.
struct ThreadChatViewOnceNotes: View {
    let message: ThreadChatMessage
    let currentUserID: UUID?
    let partnerName: String

    static func hasNotes(_ message: ThreadChatMessage) -> Bool {
        message.savedByUserID != nil || message.screenshotAt != nil
    }

    var body: some View {
        VStack(alignment: message.senderUserID == currentUserID ? .trailing : .leading, spacing: 2) {
            if let savedBy = message.savedByUserID {
                note(savedBy == currentUserID ? .chatViewOnceSavedByYou : .chatViewOnceSavedByPartner(partnerName),
                     symbol: "bookmark.fill")
            }
            if message.screenshotAt != nil {
                // Only the person it was sent to can take one while it is open.
                note(message.senderUserID == currentUserID
                    ? .chatViewOnceScreenshotPartner(partnerName) : .chatViewOnceScreenshotYou,
                    symbol: "camera.viewfinder")
            }
        }
    }

    private func note(_ text: LocalizedStringResource, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(text)
        }
        .font(.caption2)
        .foregroundStyle(.paeoniaTextTertiary)
        .padding(.horizontal, PaeoniaSpacing.space4)
    }
}
