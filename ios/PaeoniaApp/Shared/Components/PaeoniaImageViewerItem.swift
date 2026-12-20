import UIKit

/// One page of the full-screen viewer: a photo, an animated GIF or a video.
struct PaeoniaImageViewerItem: Identifiable {
    struct Photo {
        /// Shows at once, until `load` replaces it with the full photo.
        var image: UIImage?
        /// A thumbnail to display only during a read. Saving, zoom and Retry
        /// still depend on the original photo.
        var loadingPreview: UIImage?
        var load: (@Sendable () async throws -> UIImage?)?
        /// The original file bytes, so Save writes the original without re-encoding.
        var saveData: (@Sendable () async throws -> Data?)?
        /// A Live Photo's clip, which plays while the person holds the photo.
        var livePhotoClip: (@Sendable () async throws -> URL)?
    }

    enum Media {
        case photo(Photo)
        /// Played one frame at a time, and saved as the same bytes, so the saved GIF still
        /// moves. It does not zoom.
        case animated(load: @Sendable () async throws -> Data?)
        /// Played with sound. Save loads the file again, because the one it played may be
        /// gone by then.
        case video(load: @Sendable () async throws -> PaeoniaVideoFile)
    }

    let id: String
    var accessibilityText: String?
    let media: Media

    init(
        id: String = UUID().uuidString,
        image: UIImage,
        accessibilityText: String? = nil,
        saveDataLoader: (@Sendable () async throws -> Data?)? = nil,
        livePhotoClip: (@Sendable () async throws -> URL)? = nil
    ) {
        self.id = id
        self.accessibilityText = accessibilityText
        self.media = .photo(Photo(image: image, saveData: saveDataLoader, livePhotoClip: livePhotoClip))
    }

    init(
        id: UUID,
        image: UIImage,
        accessibilityText: String? = nil,
        saveDataLoader: (@Sendable () async throws -> Data?)? = nil
    ) {
        self.init(id: id.uuidString, image: image, accessibilityText: accessibilityText, saveDataLoader: saveDataLoader)
    }

    init(
        id: String,
        image: UIImage? = nil,
        loadingPreview: UIImage? = nil,
        accessibilityText: String? = nil,
        saveDataLoader: (@Sendable () async throws -> Data?)? = nil,
        livePhotoClip: (@Sendable () async throws -> URL)? = nil,
        imageLoader: @escaping @Sendable () async throws -> UIImage?
    ) {
        self.id = id
        self.accessibilityText = accessibilityText
        self.media = .photo(Photo(
            image: image, loadingPreview: loadingPreview, load: imageLoader, saveData: saveDataLoader,
            livePhotoClip: livePhotoClip
        ))
    }

    init(
        id: UUID,
        image: UIImage? = nil,
        loadingPreview: UIImage? = nil,
        accessibilityText: String? = nil,
        saveDataLoader: (@Sendable () async throws -> Data?)? = nil,
        livePhotoClip: (@Sendable () async throws -> URL)? = nil,
        imageLoader: @escaping @Sendable () async throws -> UIImage?
    ) {
        self.init(
            id: id.uuidString, image: image, loadingPreview: loadingPreview, accessibilityText: accessibilityText,
            saveDataLoader: saveDataLoader, livePhotoClip: livePhotoClip, imageLoader: imageLoader
        )
    }

    init(
        id: String,
        accessibilityText: String? = nil,
        animatedDataLoader: @escaping @Sendable () async throws -> Data?
    ) {
        self.id = id
        self.accessibilityText = accessibilityText
        self.media = .animated(load: animatedDataLoader)
    }

    init(
        id: String,
        accessibilityText: String? = nil,
        videoFile: @escaping @Sendable () async throws -> PaeoniaVideoFile
    ) {
        self.id = id
        self.accessibilityText = accessibilityText
        self.media = .video(load: videoFile)
    }
}

struct PaeoniaImageViewerSelection: Identifiable {
    let id = UUID()
    let items: [PaeoniaImageViewerItem]
    let initialItemID: String

    init(items: [PaeoniaImageViewerItem], initialItemID: String) {
        self.items = items
        self.initialItemID = initialItemID
    }

    init(id: String = UUID().uuidString, image: UIImage) {
        self.items = [PaeoniaImageViewerItem(id: id, image: image)]
        self.initialItemID = id
    }

    init(id: UUID, image: UIImage) {
        self.init(id: id.uuidString, image: image)
    }
}
