import AVFoundation
import SwiftUI
import UIKit

/// The partner's one look at a view-once photo or video, over the whole screen. A video loops.
/// A tap or a swipe down closes it, a pinch zooms, and "Save to chat" keeps the message for good. The message
/// opens just before the picture shows, so a failed open never shows it, and only when the person can see it
/// (`ThreadChatViewOnceReveal`). While it can be seen, a screenshot or a screen recording is noted once, so
/// the sender sees it. Closing an opened one without keeping it drops this phone's copy.
struct ThreadChatViewOnceViewer: View {
    let attachment: ThreadChatAttachment
    /// The photo, already decoded. Without it the viewer reads the file itself.
    var preparedPhoto: UIImage?
    /// Keeps the message in the chat. Returns whether that was saved to send.
    let onSave: () async -> Bool
    /// Whether the viewer drags itself away on a swipe down. Off when the zoom transition's own
    /// swipe closes it, which would fight this one.
    var ownsSwipeDown: Bool
    var mediaCache: (any MediaCacheEvicting)?

    private enum Picture {
        case photo(UIImage)
        case video
    }

    @State private var reveal: ThreadChatViewOnceReveal
    @State private var picture: Picture?
    @State private var loadAttempt = 0
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    @State private var interruptionEnd: InterruptionEnd?
    @State private var standstill: VideoStandstill?
    /// The viewer's own copy of the video, so a cache cleanup while it plays can't stop it.
    @State private var videoCopy: URL?
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var dragOffset: CGFloat = 0
    @State private var isZoomed = false
    @State private var isPinching = false
    @State private var zoomControls = PaeoniaImageZoomController()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    /// A swipe released past this, or faster than `closingSpeed`, closes the viewer.
    private static let closingDistance: CGFloat = 120
    private static let closingSpeed: CGFloat = 800

    /// `onOpen` opens the message for good, just before the picture shows (`ThreadChatViewModel.openViewOnce`).
    init(
        attachment: ThreadChatAttachment,
        preparedPhoto: UIImage? = nil,
        onOpen: @escaping (_ show: () -> Bool) async -> ThreadChatViewOnceOpening,
        onSave: @escaping () async -> Bool,
        onScreenshot: @escaping () -> Void,
        ownsSwipeDown: Bool = true,
        mediaCache: (any MediaCacheEvicting)? = DailyAnswerMediaImageService.shared
    ) {
        self.attachment = attachment
        self.preparedPhoto = preparedPhoto
        self.onSave = onSave
        self.ownsSwipeDown = ownsSwipeDown
        self.mediaCache = mediaCache
        _reveal = State(initialValue: ThreadChatViewOnceReveal(
            open: onOpen,
            onScreenshot: onScreenshot,
            onOpenedAfterClosing: { Self.dropCopy(of: attachment, in: mediaCache) },
            isLeaving: { PaeoniaAppWindow.presentedControllers.contains(where: \.isBeingDismissed) }
        ))
    }

    var body: some View {
        ZStack {
            tapArea
            media
                .overlay { VideoPlayOnButton(standstill: standstill) { player.play() } }
                // The picture fits above Save to chat, so the button never covers it.
                .padding(.bottom, reveal.isShowing ? PaeoniaSpacing.compactButtonHeight : 0)
                .scaleEffect(1 - min(dragOffset / 1_000, 0.15))
                .offset(y: dragOffset)
            controls
                .opacity(isZoomed && !showsCloseButton ? 0 : 1 - min(dragOffset / Self.closingDistance, 1))
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        // The system's swipe down would close a zoomed picture that is only being moved, and it closes
        // without `close`, so before the picture shows the viewer's own swipe does it.
        .interactiveDismissDisabled(isZoomed || isPinching || !reveal.isShowing)
        .accessibilityAction(.escape, close)
        // Try again loads here too, so closing the viewer also stops a retry.
        .task(id: loadAttempt) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            reveal.noteScreenshot()
        }
        .onChange(of: sight, initial: true) { reveal.update(sight, isCaptured: isSceneCaptured) }
        .onChange(of: isSceneCaptured) { reveal.update(sight, isCaptured: isSceneCaptured) }
        .onChange(of: reveal.isPlaying) { _, isPlaying in
            guard case .video = picture else { return }
            standstill = isPlaying ? VideoStandstill(of: player) : nil
            if isPlaying { player.play() } else { player.pause() }
            interruptionEnd = isPlaying ? InterruptionEnd { [player] in player.play() } : nil
        }
        .onChange(of: reveal.failure) { _, failure in
            if failure != nil { dropPicture() }
        }
        .onDisappear(perform: finish)
    }

    /// The App Lock's cover and the call's screen are windows over this one.
    private var sight: ThreadChatViewOnceReveal.Sight {
        guard scenePhase != .background, !AppLockModel.shared.isCovering, PresenceFront.shared.state.shows(.anyPlace)
        else { return .covered }
        return scenePhase == .active ? .clear : .behindSystem
    }

    // MARK: - Media

    /// A tap anywhere closes, and a swipe down pulls the picture away. The picture does the same in
    /// its own frame, and VoiceOver closes with its escape gesture or the close button.
    private var tapArea: some View {
        Color.black
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: tapped)
            .gesture(swipeDown, including: ownsSwipeDown || !reveal.isShowing ? .all : .subviews)
            .accessibilityAddTraits(.isButton)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var media: some View {
        Group {
            if let failure = reveal.failure {
                PaeoniaImageViewerLoadFailure(failure: failure, description: attachment.accessibilityText) {
                    reveal.retry()
                    loadAttempt += 1
                }
            } else if reveal.isShowing, let picture {
                shown(picture)
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .allowsHitTesting(reveal.isShowing || reveal.failure != nil)
        .accessibilityElement(children: reveal.failure != nil ? .contain : .ignore)
        .accessibilityLabel(Text(attachment.kind == .video ? .chatViewOnceVideo : .chatViewOncePhoto))
        .accessibilityValue(Text(verbatim: attachment.accessibilityText ?? ""))
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("chat.viewOnce.media")
    }

    @ViewBuilder
    private func shown(_ picture: Picture) -> some View {
        switch picture {
        case let .photo(image):
            zoomable(.image(image), cornerRadius: ThreadChatBubbleShape.radius)
        case .video:
            // Without a stored size the video's frame is unknown, so it can't be rounded.
            zoomable(
                .video(player, size: videoSize ?? .zero),
                cornerRadius: videoSize == nil ? 0 : ThreadChatBubbleShape.radius
            )
        }
    }

    private var controls: some View {
        VStack {
            if showsCloseButton {
                HStack {
                    PaeoniaViewerCloseButton(accessibilityIdentifier: "chat.viewOnce.close", action: close)
                    Spacer()
                }
            }
            Spacer()
            if reveal.isShowing { saveButton.partnerOverlayRegion(.avoid) }
        }
        .padding([.top, .horizontal], PaeoniaSpacing.space16)
    }

    private var saveButton: some View {
        Button {
            Task { await save() }
        } label: {
            Label {
                Text(isSaved ? .chatViewOnceSaved : .chatViewOnceSave)
            } icon: {
                Image(systemName: isSaved ? "checkmark" : "bookmark")
                    .accessibilityHidden(true)
            }
            .font(Self.saveFont)
            .opacity(isSaving ? 0 : 1)
            .overlay { if isSaving { ProgressView().controlSize(.small).tint(.white) } }
            .paeoniaTapTarget()
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(isSaving || isSaved)
        .accessibilityIdentifier("chat.viewOnce.save")
    }

    /// Smaller than a screen's main button, so it doesn't compete with the picture.
    private static let saveFont = Font.subheadline.weight(.semibold)

    /// A tap or a swipe closes it, so only assistive technology needs the button.
    private var showsCloseButton: Bool {
        voiceOverEnabled || switchControlEnabled
    }

    // MARK: - Actions

    private func load() async {
        do {
            let loaded: Picture? = if let preparedPhoto { .photo(preparedPhoto) } else { try await loadedPicture() }
            // Closed while it loaded, so it stays unopened.
            guard !Task.isCancelled else { return dropPicture() }
            picture = loaded
            if loaded == nil { reveal.failed(.other) } else { reveal.loaded() }
        } catch {
            reveal.failed(PaeoniaFailure(error))
        }
    }

    /// The picture, ready to show, or nil when its file can't be read.
    private func loadedPicture() async throws -> Picture? {
        if attachment.kind == .video {
            let source = try await ThreadChatAttachmentLayout.videoFile(of: attachment, priority: .playback)
            let copy = try await Self.privateCopy(of: source)
            videoCopy = copy
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: copy))
            return .video
        }
        guard let data = await ThreadChatAttachmentLayout.imageData(of: attachment),
              let image = await MemoryImageDecoding.downsample(
                data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
              )
        else { return nil }
        return .photo(image)
    }

    private func save() async {
        guard !isSaving, !isSaved else { return }
        isSaving = true
        defer { isSaving = false }
        if await onSave() {
            isSaved = true
            PaeoniaHaptics.selection()
            AccessibilityNotification.Announcement(String(localized: .chatViewOnceSaved)).post()
        }
    }

    private func close() {
        reveal.close()
        dismiss()
    }

    private func finish() {
        reveal.close()
        dropPicture()
        // An unopened one waits in the chat for another try.
        guard reveal.isOpened, !isSaved else { return }
        Self.dropCopy(of: attachment, in: mediaCache)
    }

    private static func dropCopy(of attachment: ThreadChatAttachment, in mediaCache: (any MediaCacheEvicting)?) {
        guard let mediaAssetID = attachment.mediaAssetID else { return }
        Task { await mediaCache?.evict(mediaAssetIDs: [mediaAssetID]) }
    }

    private func dropPicture() {
        picture = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        if let videoCopy { try? FileManager.default.removeItem(at: videoCopy) }
        videoCopy = nil
    }

    @concurrent
    private nonisolated static func privateCopy(of source: URL) async throws -> URL {
        try PrivateMediaWorkspace.viewOnceCopy(of: source)
    }
}

// MARK: - Touches

extension ThreadChatViewOnceViewer {
    /// The bubble's corner, so the picture keeps the shape it grew out of. A pinch zooms it, with no
    /// double tap, because every tap that closes would wait for a second one.
    private func zoomable(_ content: PaeoniaZoomableContent, cornerRadius: CGFloat) -> some View {
        PaeoniaZoomableMediaView(
            content: content,
            isActive: true,
            controls: zoomControls,
            onZoomStateChanged: { zoomed in
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isZoomed = zoomed }
            },
            onTap: tapped,
            doubleTapZooms: false,
            cornerRadius: cornerRadius,
            onPinchChanged: { pinching in
                isPinching = pinching
                if pinching { settle() }
            }
        )
        .simultaneousGesture(swipeDown, including: ownsSwipeDown && !isZoomed && !isPinching ? .all : .subviews)
    }

    private var videoSize: CGSize? {
        guard let width = attachment.width, let height = attachment.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private var swipeDown: some Gesture {
        DragGesture(minimumDistance: PaeoniaSpacing.space12)
            .onChanged { dragOffset = max(0, $0.translation.height) }
            .onEnded { value in
                if dragOffset > Self.closingDistance || value.velocity.height > Self.closingSpeed {
                    close()
                } else {
                    settle()
                }
            }
    }

    private func settle() {
        guard dragOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
    }

    /// A zoomed picture goes back to its place first. A video that iOS paused plays on, because closing it
    /// drops it for good.
    private func tapped() {
        if isZoomed {
            zoomControls.fit()
        } else if standstill?.isStill == true {
            player.play()
        } else {
            close()
        }
    }
}
