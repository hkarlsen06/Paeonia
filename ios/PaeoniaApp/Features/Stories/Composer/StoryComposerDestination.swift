import Foundation

/// Where the story camera and editor send what they make: a story (`StoriesViewModel`), or a
/// photo or video to view once in a chat (`ThreadChatViewOnceDestination`).
protocol StoryComposerDestination: AnyObject {
    /// True while a send is being saved. The composer stays open and its controls wait.
    var isPosting: Bool { get }
    var isCurrent: Bool { get }
    /// Hand the media to the editor before releasing the saved copy.
    func restoreComposerDraft(_ receive: (StoryDraft) async -> Bool) async
    /// The line above Share, or nil when there is nothing to explain.
    func explainer(partnerName: String) -> LocalizedStringResource?
    /// What VoiceOver says a share does, or nil when its label says it all.
    func shareHint(partnerName: String) -> LocalizedStringResource?
    func shareLabel(partnerName: String) -> LocalizedStringResource
    var compactShareLabel: LocalizedStringResource { get }
    /// True when the viewer lets media close to the screen's shape fill it (`MediaFit`).
    /// The editor then shows it the same way, so it never shows more than the partner sees.
    var mediaMayFill: Bool { get }
    /// The question before the photo or video is thrown away.
    var discardTitle: LocalizedStringResource { get }
    /// Returns true once the queue holds it. The composer then closes. On false the composer
    /// keeps the media, and the destination has said what went wrong.
    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool
}

extension StoryComposerDestination {
    var isCurrent: Bool { true }
    func explainer(partnerName _: String) -> LocalizedStringResource? { nil }
    func shareHint(partnerName _: String) -> LocalizedStringResource? { nil }
    func restoreComposerDraft(_: (StoryDraft) async -> Bool) {}
}

/// One camera presentation belongs to one relationship, even if rendering finishes later.
final class StoryComposerSession: StoryComposerDestination, Identifiable {
    let id = UUID()
    private let model: StoriesViewModel
    private let privacy: LocalPrivacyWriteGuard.Token

    init(model: StoriesViewModel, owner: UUID) {
        self.model = model
        privacy = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
    }

    var isCurrent: Bool { model.composerID == id && LocalPrivacyWriteGuard.shared.isCurrent(privacy) }
    var isPosting: Bool { model.isPosting }

    func finish() { model.endComposer(id) }

    func restoreComposerDraft(_ receive: (StoryDraft) async -> Bool) async {
        await model.restoreComposerDraft(for: self) { draft in
            let prepared = try await draft.copyForComposer(in: StoryComposerModel.draftDirectory())
            guard isCurrent, !Task.isCancelled, await receive(prepared) else {
                if case let .video(video) = prepared.media {
                    try? FileManager.default.removeItem(at: video.fileURL)
                }
                return false
            }
            return true
        }
    }

    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool {
        guard isCurrent else { return false }
        return await model.post(media, caption: caption, accessibilityText: accessibilityText)
    }

    func shareHint(partnerName: String) -> LocalizedStringResource? {
        .storiesComposerShareHint(partnerName)
    }

    func shareLabel(partnerName: String) -> LocalizedStringResource {
        .storiesComposerShare(partnerName)
    }

    var compactShareLabel: LocalizedStringResource { .commonShare }
    var mediaMayFill: Bool { true }

    var discardTitle: LocalizedStringResource { .storiesComposerDiscardTitle }
}
