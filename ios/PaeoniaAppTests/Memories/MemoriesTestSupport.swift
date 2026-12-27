import Foundation
import UIKit
@testable import PaeoniaApp

struct MemoriesTestEnvironment {
    let viewModel: MemoriesViewModel
    let pendingStore: InMemoryPendingSyncOperationRepository
    let memoryStore: InMemoryMemoryRecordRepository
    let imageCache: MemoryTestImageCache
    let userID: UUID
    let coupleID: UUID
}

@MainActor
func makeMemoriesTestEnvironment(
    imageProvider: (any MemoryMediaImageProviding)?,
    photoSaver: any PhotoLibrarySaving,
    draftStore: (any MemoryDraftStoring)?
) -> MemoriesTestEnvironment {
    let memoryStore = InMemoryMemoryRecordRepository()
    let pendingStore = InMemoryPendingSyncOperationRepository()
    let service = MemoryDataService(memoryStore: memoryStore, pendingOperationStore: pendingStore)
    let imageCache = MemoryTestImageCache()
    let viewModel = MemoriesViewModel(
        memoryService: service,
        operationProvider: MemoryTestOperationProvider(),
        mediaImageCache: imageCache,
        imageProvider: imageProvider,
        photoSaver: photoSaver,
        draftStore: draftStore ?? makeIsolatedMemoryDraftStore()
    )
    return MemoriesTestEnvironment(
        viewModel: viewModel,
        pendingStore: pendingStore,
        memoryStore: memoryStore,
        imageCache: imageCache,
        userID: UUID(),
        coupleID: UUID()
    )
}

func makeMemoryTestImageData(color: UIColor) -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
    let image = renderer.image { context in
        color.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    return image.jpegData(compressionQuality: 0.9) ?? Data()
}

@MainActor
final class MemoryTestOperationProvider: SyncClientOperationProviding {
    private var sequence: Int64 = 0
    private let clientID = UUID()

    func makeOperation() -> SyncClientOperation {
        sequence += 1
        return SyncClientOperation(clientID: clientID, clientSequence: sequence)
    }
}

actor MemoryTestImageCache {
    private(set) var cachedMediaAssetIDs: [UUID] = []

    func cacheImageData(_ data: Data, for mediaAssetID: UUID, context _: MediaReadContext) {
        guard !data.isEmpty else { return }
        cachedMediaAssetIDs.append(mediaAssetID)
    }
}

extension MemoryTestImageCache: MemoryMediaImageCacheWriting {}

actor MemoryTestMediaUploader {
    struct Call: Equatable {
        let mediaAssetID: UUID?
        let reserveOperationID: UUID
        let mimeType: String
    }

    /// 1-based upload calls that fail.
    private let failingCalls: Set<Int>
    private(set) var uploadCount = 0
    private(set) var calls: [Call] = []

    init(failingCalls: Set<Int> = []) {
        self.failingCalls = failingCalls
    }

    func uploadMedia(
        _ media: MemoryUploadMedia,
        memoryMediaID: UUID,
        coupleID: UUID,
        reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) throws -> MemoryMediaUploadResult {
        uploadCount += 1
        let call = uploadCount
        calls.append(Call(
            mediaAssetID: media.mediaAssetID, reserveOperationID: reserveOperation.id, mimeType: media.mimeType
        ))
        if failingCalls.contains(call) {
            throw MediaUploadError.finalizeFailed
        }
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: media.mediaAssetID ?? UUID())
    }
}

extension MemoryTestMediaUploader: MemoryMediaUploading {}

nonisolated final class MemoryTestPhotoSaver: PhotoLibrarySaving, @unchecked Sendable {
    func saveImage(_ data: Data) -> PhotoLibrarySaveResult {
        .saved
    }

    func saveVideo(fileURL: URL) -> PhotoLibrarySaveResult {
        .saved
    }

    func saveLivePhoto(_ data: Data, clipURL: URL) -> PhotoLibrarySaveResult {
        .saved
    }
}

/// A draft store backed by a throwaway defaults suite and temp directory, so tests never
/// touch the app's real drafts.
@MainActor
func makeIsolatedMemoryDraftStore() -> LocalMemoryDraftStore {
    let name = "MemoryDraftTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(name, isDirectory: true)
    return LocalMemoryDraftStore(defaults: defaults, directoryURL: directory)
}

extension MemoriesViewModel {
    /// A call photo whose clip is ready the moment the shutter is pressed.
    func keepCallPhoto(_ photo: Data, motion: PreparedVideo?, callID: UUID) async -> UUID? {
        await callPhotoKeeper(callID: callID)?(photo, motion)
    }
}
