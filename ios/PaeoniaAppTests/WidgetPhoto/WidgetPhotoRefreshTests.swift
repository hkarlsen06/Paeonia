import Foundation
import Testing
@testable import PaeoniaApp

/// The photo screen's one-shot read must not undo a write the live feed made while it ran.
@MainActor
struct WidgetPhotoRefreshTests {
    private let owner = UUID()

    private func photo() -> RemoteWidgetPhoto {
        RemoteWidgetPhoto(id: UUID(), mediaAssetID: UUID(), width: 600, height: 800,
                          sentAt: Date(timeIntervalSince1970: 1_800_000_000), senderName: "Robin")
    }

    @Test func aReadFromBeforeThePartnerRemovedTheirPhotoNeverBringsItBack() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileWidgetPhotoCache(directoryURL: directory)
        let mine = photo()
        let beforeRemoval = RemoteWidgetPhotos(fromPartner: photo(), fromMe: mine)
        let afterRemoval = RemoteWidgetPhotos(fromPartner: nil, fromMe: mine)
        let model = WidgetPhotoViewModel(
            ownerUserID: owner, coupleID: UUID(),
            gateway: LiveWriteDuringReadGateway(cache: cache, owner: owner, live: afterRemoval, read: beforeRemoval),
            cache: cache)

        await model.refresh()

        #expect(await cache.photos(ownerUserID: owner) == afterRemoval)
        #expect(model.photos == afterRemoval)
    }
}

/// Answers a read with `read`, after the live feed saved `live` while the read was on its way.
private struct LiveWriteDuringReadGateway: WidgetPhotoGatewaying {
    let cache: any WidgetPhotoCaching
    let owner: UUID
    let live: RemoteWidgetPhotos
    let read: RemoteWidgetPhotos
    func photos() async -> RemoteWidgetPhotos {
        await cache.save(live, ownerUserID: owner)
        return read
    }
    func send(_ photo: CleanPhoto, coupleID: UUID, attempt: WidgetPhotoSendAttempt) throws -> UUID {
        throw URLError(.notConnectedToInternet)
    }
    func remove(operation: SyncClientOperation) throws {
        throw URLError(.notConnectedToInternet)
    }
}
