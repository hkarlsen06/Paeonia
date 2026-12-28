import Foundation

/// The picture as it was when the person tapped Send, kept on the phone until every ticked place has
/// its write in the outbox. If the app closes in between, the camera opens with the picture still
/// there. Nothing sends it by itself, so it never goes anywhere twice.
///
/// It is kept like a chat's unsent photos, so signing out, a breakup and the cleanup of old files
/// (`OutgoingMediaSweep`) already look after it.
nonisolated struct CameraUnsentPicture: Sendable {
    /// Stands in for a chat. No question has this id.
    private static let subject = ThreadChatSubject.question(UUID(uuid: (
        0xCA, 0x3E, 0x8A, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1
    )))
    private let store: FileThreadChatAttachmentDraftStore
    let key: ThreadChatAttachmentDraftKey
    private let generation: Int

    init(ownerUserID: UUID, coupleID: UUID, store: FileThreadChatAttachmentDraftStore) {
        self.store = store
        key = ThreadChatAttachmentDraftKey(ownerUserID: ownerUserID, coupleID: coupleID, subject: Self.subject)
        generation = store.generation
    }

    @concurrent
    func save(_ media: StoryPostMedia, words: String, accessibilityText: String) async {
        guard let writer = store.beginEditing(key, generation: generation) else { return }
        let attachment: ThreadChatAttachment
        switch media {
        case let .photo(data):
            attachment = ThreadChatAttachment(kind: .photo, local: .bytes(data), accessibilityText: accessibilityText)
        case let .video(video):
            guard let copy = try? await CameraPicture.copy(video, to: ThreadChatMediaFiles.directory) else { return }
            attachment = ThreadChatAttachment(
                kind: .video, local: .file(name: copy.lastPathComponent), width: video.width, height: video.height,
                durationMs: video.durationMs, accessibilityText: accessibilityText
            )
        }
        let draft = ThreadChatAttachmentDraft(attachments: [attachment], caption: words)
        if (try? store.save(draft, for: key, generation: generation, writerID: writer)) != true {
            ThreadChatMediaFiles.delete([attachment])
        }
    }

    @concurrent
    func read() async -> StoryDraft? {
        guard let draft = try? store.read(key, generation: generation), let attachment = draft.attachments.first
        else { return nil }
        let media: StoryPostMedia
        if let data = attachment.localBytes {
            media = .photo(data)
        } else if let url = attachment.localFileURL,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            media = .video(PreparedVideo(
                fileURL: url, width: attachment.width ?? 0, height: attachment.height ?? 0,
                durationMs: attachment.durationMs ?? 0, byteSize: Int64(size)
            ))
        } else {
            return nil
        }
        return StoryDraft(media: media, caption: draft.caption, accessibilityText: attachment.accessibilityText ?? "")
    }

    @concurrent
    func remove() async {
        guard let writer = store.beginEditing(key, generation: generation) else { return }
        let attachments = (try? store.read(key, generation: generation))?.attachments ?? []
        try? store.remove(key, generation: generation, writerID: writer)
        ThreadChatMediaFiles.delete(attachments)
    }
}
