import Foundation
import Photos

/// The outcome of trying to add an image or a video to the device's photo library.
enum PhotoLibrarySaveResult: Equatable, Sendable {
    /// The image or video was added to the photo library.
    case saved
    /// The person has turned off permission for Paeonia to add to their photos.
    /// They need to change it in the system Settings before we can save.
    case permissionDenied
    /// Something else went wrong while saving (e.g. out of storage).
    case failed
}

/// Adds an image or a video to the device's photo library, asking for add-only access
/// the first time. Abstracted behind a protocol so the save flow can be unit-tested
/// without touching the real photo library.
nonisolated protocol PhotoLibrarySaving: Sendable {
    /// `data` is encoded image data, such as PNG or JPEG.
    func saveImage(_ data: Data) async -> PhotoLibrarySaveResult
    /// `fileURL` is a video file, such as an mp4. Photos copies it, so the file stays.
    func saveVideo(fileURL: URL) async -> PhotoLibrarySaveResult
    /// `data` is the photo and `clipURL` its clip, which Photos keeps together as a Live Photo.
    func saveLivePhoto(_ data: Data, clipURL: URL) async -> PhotoLibrarySaveResult
}

extension PhotoLibrarySaving {
    /// Saves a Live Photo as one. When its clip cannot load, or Photos takes no pair, it saves the
    /// photo still, so the person has the photo, and `savedStill` says it does not move.
    func saveLivePhoto(
        _ data: Data, loadingClip loadClip: () async throws -> URL?
    ) async -> (result: PhotoLibrarySaveResult, savedStill: Bool) {
        if let clip = try? await loadClip() {
            let live = await saveLivePhoto(data, clipURL: clip)
            guard live == .failed else { return (live, false) }
        }
        return (await saveImage(data), true)
    }
}

/// Live implementation backed by the Photos framework. Uses add-only access,
/// which is the least the feature needs: it never reads the user's existing
/// photos, it only writes new ones.
struct PhotoLibrarySaver: PhotoLibrarySaving {
    func saveImage(_ data: Data) async -> PhotoLibrarySaveResult {
        await save { $0.addResource(with: .photo, data: data, options: nil) }
    }

    func saveVideo(fileURL: URL) async -> PhotoLibrarySaveResult {
        await save { $0.addResource(with: .video, fileURL: fileURL, options: nil) }
    }

    func saveLivePhoto(_ data: Data, clipURL: URL) async -> PhotoLibrarySaveResult {
        // Asks first, so nothing is written for a person who said no.
        if let refused = await authorizationFailure() { return refused }
        guard let pair = try? await LivePhotoPair.write(photo: data, clip: clipURL) else { return .failed }
        defer { pair.remove() }
        return await save { request in
            request.addResource(with: .photo, fileURL: pair.photoURL, options: nil)
            request.addResource(with: .pairedVideo, fileURL: pair.clipURL, options: nil)
        }
    }

    private func save(
        _ addResource: @escaping @Sendable (PHAssetCreationRequest) -> Void
    ) async -> PhotoLibrarySaveResult {
        if let refused = await authorizationFailure() { return refused }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                addResource(PHAssetCreationRequest.forAsset())
            }
            return .saved
        } catch {
            return .failed
        }
    }

    /// Nil when Paeonia may add to the photo library.
    private func authorizationFailure() async -> PhotoLibrarySaveResult? {
        switch await ensureAddAuthorization() {
        case .authorized, .limited:
            nil
        case .denied, .restricted:
            .permissionDenied
        case .notDetermined:
            .failed
        @unknown default:
            .failed
        }
    }

    /// Returns the current add-only status, prompting once if the person hasn't
    /// been asked yet.
    private func ensureAddAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard current == .notDetermined else {
            return current
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }
}
