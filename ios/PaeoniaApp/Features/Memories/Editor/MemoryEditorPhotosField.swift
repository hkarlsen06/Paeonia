import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

/// The photos part of the memory form: photos and videos already on the memory, ones
/// picked for this save, placeholders while picked ones load, and the library and camera
/// buttons. A memory being edited shows them in a strip over its fields. A new memory gives them
/// a step of their own, in a grid.
struct MemoryEditorPhotosField: View {
    enum Arrangement {
        case strip
        case grid
    }

    var arrangement = Arrangement.strip
    @Binding var media: [MemoryDraftMedia]
    @Binding var existingDescriptions: [UUID: String]
    @Binding var removedExistingMediaIDs: Set<UUID>
    /// Picked photos still loading and videos still being prepared. The form can't save
    /// until they're in.
    let loadingCount: Int
    /// Called when a pick of `count` starts. It gives the closure that takes what loaded, which can
    /// be long after this form was closed.
    let importMedia: (_ count: Int) -> MemoryMediaLanding
    let existingMedia: [MemoryMediaSnapshot]
    let currentUserID: UUID?
    let allowsPhotos: Bool
    let isSaving: Bool

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.memoryCamera) var camera
    @State private var soundTracks: [UUID: Bool] = [:]
    @State private var pickerItems: [PhotosPickerItem] = []
    @State var isLibraryPresented = false
    @State var isCameraRequested = false
    @State private var imageViewerSelection: PaeoniaImageViewerSelection?

    private let thumbnailSize: CGFloat = 104

    var body: some View {
        Group {
            switch arrangement {
            case .strip: strip
            case .grid: grid
            }
        }
        .onChange(of: pickerItems) { _, items in
            loadPickedMedia(items)
        }
        .photosPicker(isPresented: $isLibraryPresented, selection: $pickerItems, matching: Self.pickable)
        .memoryCamera(isRequested: $isCameraRequested, onCapture: appendCapturedPhoto) {
            isLibraryPresented = true
        }
        .paeoniaImageViewer(selection: $imageViewerSelection)
    }

    private static let pickable = PHPickerFilter.any(of: [.images, .videos])

    private var strip: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if !visibleExistingMedia.isEmpty || !media.isEmpty || loadingCount > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PaeoniaSpacing.space8) {
                        ForEach(visibleExistingMedia, id: \.memoryMediaID) { media in
                            existingPhotoEditor(media)
                        }
                        ForEach(media) { item in
                            stagedMediaEditor(item)
                        }
                        ForEach(0..<loadingCount, id: \.self) { _ in
                            loadingThumbnail
                        }
                    }
                }
            }

            if allowsPhotos {
                pickerControls
            }
        }
    }

    private func existingPhotoEditor(_ media: MemoryMediaSnapshot) -> some View {
        VStack {
            existingThumbnail(media)
            if media.ownerUserID == currentUserID {
                PhotoDescriptionField(text: Binding(
                    get: {
                        existingDescriptions[media.mediaAssetID] ?? media.accessibilityText ?? ""
                    },
                    set: { existingDescriptions[media.mediaAssetID] = $0 }
                ))
                .frame(width: 200)
                .disabled(isSaving)
            }
        }
    }

    private func stagedMediaEditor(_ item: MemoryDraftMedia) -> some View {
        VStack {
            stagedThumbnail(item)
            if let clip = item.motion {
                Label(soundLabel(item), systemImage: "livephoto")
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityHidden(true)
                    .task(id: item.id) { await readSound(of: clip, in: item) }
                Button(.memoriesEditorLiveStill) {
                    useStill(item)
                }
                .font(PaeoniaTypography.body)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .disabled(isSaving)
            }
            descriptionField(item)
                .frame(width: 200)
        }
    }

    func descriptionField(_ item: MemoryDraftMedia) -> some View {
        PhotoDescriptionField(text: Binding(
            get: { media.first { $0.id == item.id }?.accessibilityText ?? "" },
            set: { value in
                if let index = media.firstIndex(where: { $0.id == item.id }) {
                    media[index].accessibilityText = value
                }
            }
        ))
        .disabled(isSaving)
    }

    private func existingThumbnail(_ media: MemoryMediaSnapshot) -> some View {
        ZStack(alignment: .topTrailing) {
            MemoryMediaImageView(
                media: media.media, context: media.mediaContext,
                accessibilityText: media.accessibilityText,
                height: thumbnailSize,
                cornerRadius: PaeoniaRadius.radius12
            )
            .frame(width: thumbnailSize)

            if media.ownerUserID == currentUserID {
                removeButton(isVideo: media.isVideo) {
                    animateStrip { _ = removedExistingMediaIDs.insert(media.memoryMediaID) }
                }
            }
        }
    }

    private func stagedThumbnail(_ item: MemoryDraftMedia) -> some View {
        stagedThumbnail(item, size: thumbnailSize, cornerRadius: PaeoniaRadius.radius12)
    }

    func stagedThumbnail(_ item: MemoryDraftMedia, size: CGFloat, cornerRadius: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            MemoryStagedMediaThumbnail(item: item, size: size, cornerRadius: cornerRadius)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onTapGesture {
                    presentStaged(item)
                }
                .accessibilityLabel(Text(verbatim: stagedAccessibilityLabel(item)))
                .accessibilityAddTraits(.isButton)

            removeButton(isVideo: item.video != nil) {
                animateStrip { media.removeAll { $0.id == item.id } }
                deleteIfUnused(item)
            }
        }
    }

    func readSound(of clip: PreparedVideo, in item: MemoryDraftMedia) async {
        let asset = AVURLAsset(url: clip.fileURL)
        if let tracks = try? await asset.loadTracks(withMediaType: .audio) {
            soundTracks[item.id] = !tracks.isEmpty
        }
    }

    func soundLabel(_ item: MemoryDraftMedia) -> LocalizedStringResource {
        guard let hasSound = soundTracks[item.id] else { return .memoriesEditorLiveUnknown }
        return hasSound ? .memoriesEditorLiveSound : .memoriesEditorLiveSilent
    }

    func useStill(_ item: MemoryDraftMedia) {
        guard let photo = item.photoData, let index = media.firstIndex(where: { $0.id == item.id }) else { return }
        // A fresh identity invalidates prepared upload and thumbnail caches.
        media[index] = MemoryDraftMedia(content: .photo(photo), accessibilityText: item.accessibilityText)
        deleteIfUnused(item)
    }

    private func deleteIfUnused(_ item: MemoryDraftMedia) {
        // If saving the updated draft failed, its old clip still belongs to the
        // on-disk copy. The outgoing-media sweep handles it after a later save, and
        // also when a saved draft can't be read now.
        guard let clip = item.motion ?? item.video,
              let saved = try? LocalMemoryDraftStore.shared.videoFileNamesInAllDrafts(),
              !saved.contains(clip.fileURL.lastPathComponent)
        else { return }
        MemoryDraftMedia.deleteVideoFiles(of: [item])
    }

    private func stagedAccessibilityLabel(_ item: MemoryDraftMedia) -> String {
        if item.motion != nil {
            return [String(localized: soundLabel(item)), item.accessibilityText.trimmedNonEmpty]
                .compactMap { $0 }.joined(separator: ", ")
        }
        guard let video = item.video else { return PhotoDescription.label(item.accessibilityText) }
        return VideoBadge.accessibilityLabel(durationMs: video.durationMs, description: item.accessibilityText)
    }

    private var loadingThumbnail: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            .fill(.paeoniaSurfaceSecondary)
            .frame(width: thumbnailSize, height: thumbnailSize)
            .overlay { ProgressView() }
            .accessibilityHidden(true)
    }

    private func removeButton(isVideo: Bool, _ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.45))
                .accessibilityHidden(true)
        }
        .padding(PaeoniaSpacing.space4)
        .accessibilityLabel(Text(isVideo ? .memoriesVideoRemove : .memoriesPhotoRemove))
        .disabled(isSaving)
    }

    /// Side by side, or stacked at the accessibility text sizes so the words don't break apart.
    private var pickerControls: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            PhotosPicker(
                selection: $pickerItems,
                maxSelectionCount: nil,
                matching: Self.pickable
            ) {
                Label {
                    Text(.memoriesEditorAddPhoto)
                } icon: {
                    Image(systemName: "photo.on.rectangle").accessibilityHidden(true)
                }
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .frame(maxWidth: .infinity)

            if camera.isAvailable() {
                Button {
                    isCameraRequested = true
                } label: {
                    Label {
                        Text(.memoriesEditorTakePhoto)
                    } icon: {
                        Image(systemName: "camera").accessibilityHidden(true)
                    }
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .frame(maxWidth: .infinity)
            }
        }
        .disabled(isSaving)
    }

    private var visibleExistingMedia: [MemoryMediaSnapshot] {
        existingMedia.filter { !removedExistingMediaIDs.contains($0.memoryMediaID) }
    }

}

extension MemoryEditorPhotosField {
    private func loadPickedMedia(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        let land = animateStrip { importMedia(items.count) }
        let ticket = VideoPreparation.ticket()
        Task {
            let (loaded, failures) = await Self.load(items, ticket: ticket)
            let isCurrent = VideoPreparation.isCurrent(ticket)
            if !isCurrent { MemoryDraftMedia.deleteVideoFiles(of: loaded) }
            // All at once, so a saved draft writes its photo files once.
            let hasLanded = animateStrip { land(isCurrent ? loaded : []) }
            if hasLanded, isCurrent, !failures.isEmpty {
                let message = failures.map { String(localized: $0) }.joined(separator: "\n")
                bannerCenter.show(.error(message: message))
            }
        }
    }

    /// A photo loads as data. A video is made small enough to send, which can take a while
    /// for a long one, and so is a Live Photo's clip. A Live Photo whose clip fails is added as
    /// a still. Also returns what to tell about the picks that failed.
    private static func load(
        _ items: [PhotosPickerItem],
        ticket: VideoPreparation.Ticket
    ) async -> ([MemoryDraftMedia], [LocalizedStringResource]) {
        var loaded: [MemoryDraftMedia] = []
        var videoFailure: (any Error)?
        var photoFailed = false
        var clipFailed = false
        for item in items {
            if item.isVideo {
                do {
                    loaded.append(MemoryDraftMedia(content: .video(try await VideoPreparation.prepare(
                        item, into: MemoryDraftMedia.videoDirectoryURL(), cap: .threeMinutes, ticket: ticket
                    ))))
                } catch {
                    // A video that is too long is the most useful to tell about.
                    if videoFailure == nil || error as? VideoTranscodeError == .tooLong { videoFailure = error }
                }
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                // The picker lists a Live Photo only as a JPEG, so every photo tries for a clip.
                do {
                    let motion = try await VideoPreparation.prepareLivePhotoClip(
                        item, into: MemoryDraftMedia.videoDirectoryURL(), ticket: ticket
                    )
                    let content = motion.map { MemoryDraftMedia.Content.livePhoto(data, motion: $0) } ?? .photo(data)
                    loaded.append(MemoryDraftMedia(content: content))
                } catch {
                    clipFailed = true
                    loaded.append(MemoryDraftMedia(content: .photo(data)))
                }
            } else {
                photoFailed = true
            }
        }
        let failures: [LocalizedStringResource?] = [
            videoFailure.flatMap { VideoLengthCap.threeMinutes.message(for: $0) },
            photoFailed ? .memoriesEditorPhotoLoadFailed : nil,
            clipFailed ? .memoriesEditorLiveUnavailable : nil
        ]
        return (loaded, failures.compactMap { $0 })
    }

    private func appendCapturedPhoto(_ data: Data) {
        guard allowsPhotos else { return }
        animateStrip { media.append(MemoryDraftMedia(content: .photo(data))) }
    }

    /// Tiles fade in and out and the strip and the fields below glide to their new
    /// place. The animation wraps the write, so it reaches the form outside this view.
    private func animateStrip<Result>(_ change: () -> Result) -> Result {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange, change)
    }

    private func presentStaged(_ item: MemoryDraftMedia) {
        switch item.content {
        case let .photo(data):
            guard let uiImage = UIImage(data: data) else { return }
            imageViewerSelection = PaeoniaImageViewerSelection(image: uiImage)
        case let .livePhoto(data, motion):
            guard let uiImage = UIImage(data: data) else { return }
            let clipURL = motion.fileURL
            let viewerItem = PaeoniaImageViewerItem(id: item.id.uuidString, image: uiImage, livePhotoClip: { clipURL })
            imageViewerSelection = PaeoniaImageViewerSelection(items: [viewerItem], initialItemID: viewerItem.id)
        case .video(let video):
            let fileURL = video.fileURL
            let viewerItem = PaeoniaImageViewerItem(id: item.id.uuidString) { PaeoniaVideoFile(url: fileURL) }
            imageViewerSelection = PaeoniaImageViewerSelection(items: [viewerItem], initialItemID: viewerItem.id)
        }
    }
}
