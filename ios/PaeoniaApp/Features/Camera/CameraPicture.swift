import Foundation

/// The camera's photo or video as each place keeps it. A video is copied every time, because the
/// editor deletes its own file when it closes, and each place deletes its copy once it is sent.
nonisolated enum CameraPicture {
    /// The words on the picture are what VoiceOver reads, unless the person described it.
    static func description(words: String, accessibilityText: String) -> String? {
        let text = accessibilityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? words : accessibilityText
        return text.isEmpty || PhotoDescription.isTooLong(text) ? nil : text
    }

    @concurrent
    fileprivate static func copy(_ video: PreparedVideo, to folder: URL) async throws -> URL {
        let name = "\(UUID().uuidString.lowercased()).\(video.fileURL.pathExtension)"
        let copy = folder.appendingPathComponent(name)
        try VideoPreparation.createOutgoingDirectory(folder)
        try FileManager.default.copyItem(at: video.fileURL, to: copy)
        return copy
    }
}

extension ThreadChatAttachment {
    /// The photo compressed like any chat photo, or a copy of the video in the chat's outgoing folder.
    @concurrent
    nonisolated static func fromCamera(
        _ media: StoryPostMedia, words: String, accessibilityText: String
    ) async -> ThreadChatAttachment? {
        let text = CameraPicture.description(words: words, accessibilityText: accessibilityText)
        switch media {
        case let .photo(data):
            return ImageCompressor.compress(data).map {
                ThreadChatAttachment(
                    kind: .photo, local: .bytes($0.data), width: $0.width, height: $0.height, accessibilityText: text
                )
            }
        case let .video(video):
            guard let copy = try? await CameraPicture.copy(video, to: ThreadChatMediaFiles.directory) else { return nil }
            return ThreadChatAttachment(
                kind: .video, local: .file(name: copy.lastPathComponent), width: video.width, height: video.height,
                durationMs: video.durationMs, accessibilityText: text
            )
        }
    }
}

extension MemoryDraftMedia {
    /// The photo, or a copy of the video in the memories' outgoing folder.
    static func fromCamera(
        _ media: StoryPostMedia, words: String, accessibilityText: String
    ) async throws -> MemoryDraftMedia {
        let text = CameraPicture.description(words: words, accessibilityText: accessibilityText) ?? ""
        switch media {
        case let .photo(data):
            return MemoryDraftMedia(content: .photo(data), accessibilityText: text)
        case let .video(video):
            let copy = try await CameraPicture.copy(video, to: videoDirectoryURL())
            return MemoryDraftMedia(
                content: .video(PreparedVideo(
                    fileURL: copy, width: video.width, height: video.height, durationMs: video.durationMs,
                    byteSize: video.byteSize
                )),
                accessibilityText: text
            )
        }
    }
}
