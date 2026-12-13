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
        // The words on the picture are what VoiceOver reads, unless the person described it.
        let description = accessibilityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? caption : accessibilityText
        guard let attachment = await Self.attachment(
            for: media, accessibilityText: PhotoDescription.isTooLong(description) ? nil : description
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

    /// The photo compressed like any chat photo, or a copy of the video in the chat's outgoing
    /// folder. A copy, because the composer deletes its own files when it closes, and keeps the
    /// video to try again when the send could not be saved.
    @concurrent
    private nonisolated static func attachment(
        for media: StoryPostMedia, accessibilityText: String?
    ) async -> ThreadChatAttachment? {
        let text = accessibilityText?.isEmpty == false ? accessibilityText : nil
        switch media {
        case let .photo(data):
            return ImageCompressor.compress(data).map {
                ThreadChatAttachment(
                    kind: .photo, local: .bytes($0.data), width: $0.width, height: $0.height, accessibilityText: text
                )
            }
        case let .video(video):
            let name = "\(UUID().uuidString.lowercased()).\(video.fileURL.pathExtension)"
            do {
                try VideoPreparation.createOutgoingDirectory(ThreadChatMediaFiles.directory)
                try FileManager.default.copyItem(at: video.fileURL, to: ThreadChatMediaFiles.url(named: name))
            } catch {
                return nil
            }
            return ThreadChatAttachment(
                kind: .video, local: .file(name: name), width: video.width, height: video.height,
                durationMs: video.durationMs, accessibilityText: text
            )
        }
    }
}
