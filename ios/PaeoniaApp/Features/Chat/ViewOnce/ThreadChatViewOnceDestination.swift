import Foundation
import Observation

enum ThreadChatCameraMode: Identifiable {
    case viewOnce
    case keep

    var id: Self { self }
}

/// Both camera shortcuts use this editor. The sender can change delivery before sending.
@Observable
final class ThreadChatViewOnceDestination: StoryComposerDestination {
    @ObservationIgnored private let chat: ThreadChatViewModel
    private var isPreparing = false

    var mode: ThreadChatCameraMode

    init(chat: ThreadChatViewModel, mode: ThreadChatCameraMode = .viewOnce) {
        self.chat = chat
        self.mode = mode
    }

    var isPosting: Bool { isPreparing || chat.isQueueing }

    func takeComposerDraft() -> StoryDraft? { nil }

    static let hasSentViewOnceKey = "chat.hasSentViewOnce"

    /// The first send explains saving up front. The menu keeps the same explanation.
    func explainer(partnerName: String) -> LocalizedStringResource? {
        UserDefaults.standard.bool(forKey: Self.hasSentViewOnceKey) ? nil : .chatViewOnceExplanation
    }

    func shareLabel(partnerName: String) -> LocalizedStringResource {
        .chatViewOnceComposerSend(partnerName)
    }

    var compactShareLabel: LocalizedStringResource { .dailyChatComposerSend }

    /// The viewer shows the whole picture (`ThreadChatViewOnceViewer`).
    var mediaMayFill: Bool { false }

    var discardTitle: LocalizedStringResource { .chatViewOnceComposerDiscardTitle }

    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool {
        guard !isPosting else { return false }
        isPreparing = true
        defer { isPreparing = false }
        guard let attachment = await ThreadChatAttachment.fromCamera(
            media, words: caption, accessibilityText: accessibilityText
        ) else {
            chat.notice = .attachmentsFailed
            return false
        }
        let sent = switch mode {
        case .viewOnce: await chat.sendViewOnce(attachment)
        case .keep: await chat.send("", attachments: [attachment])
        }
        if !sent {
            ThreadChatMediaFiles.delete([attachment])
        } else if mode == .viewOnce {
            UserDefaults.standard.set(true, forKey: Self.hasSentViewOnceKey)
        }
        return sent
    }
}
