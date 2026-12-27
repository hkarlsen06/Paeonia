import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// Which photos the phone looks at for Search, and what it keeps of them.
struct PhotoContentsTests {
    private let owner = HistoryArchive.Owner(userID: UUID(), coupleID: UUID())
    private let archive = HistoryArchive(
        directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoContentsTests-\(UUID().uuidString)", isDirectory: true)
    )
    private let photos = (0..<50).map { _ in CouplePhoto(assetID: UUID(), context: .init(.memory)) }

    @Test func eachPhotoIsLookedAtOnceAndLeavesWithItsMemory() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let phone = Phone(saved: photos.map(\.assetID))
        await look(at: photos, on: phone)
        #expect(await archive.photos(of: owner).count == 50)
        #expect(phone.looked == 50)
        await look(at: Array(photos.dropFirst(10)), on: phone)
        #expect(phone.looked == 50)
        #expect(Set(await archive.photos(of: owner).keys) == Set(photos.dropFirst(10).map(\.assetID)))
    }

    @Test func aPhotoThatIsNotOnThePhoneIsFetchedOnlyOverWiFiAndAFewAtATime() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let phone = Phone(saved: [photos[7].assetID])
        await look(at: photos, on: phone, isOnWiFi: false)
        #expect(phone.fetched == 0)
        #expect(Set(await archive.photos(of: owner).keys) == [photos[7].assetID])
        await look(at: photos, on: phone, isOnWiFi: true)
        #expect(phone.fetched == 40)
        #expect(await archive.photos(of: owner).count == 41)
    }

    @Test func leavingWiFiStopsTheRemainingPhotoDownloads() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let phone = Phone(saved: [])
        let reader = PhotoContentsReader(
            archive: archive, load: { phone.file($0, fetches: $1) }, recognise: { _ in try phone.look() },
            mayFetch: { phone.fetched == 0 }
        )
        for await _ in reader.read(photos, of: owner, unlessPurgedSince: 0) {}
        #expect(phone.fetched == 1)
    }

    @Test func olderHistorySharesThePhotoLimitWithTheFirstRead() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let phone = Phone(saved: [])
        let reader = PhotoContentsReader(
            archive: archive, load: { phone.file($0, fetches: $1) }, recognise: { _ in try phone.look() },
            mayFetch: { true }
        )
        for await _ in reader.read(Array(photos.prefix(15)), of: owner, unlessPurgedSince: 0) {}
        for await _ in reader.read(photos, of: owner, unlessPurgedSince: 0) {}
        #expect(phone.fetched == 40)
        await look(at: photos, on: phone)
        #expect(phone.fetched == 50)
    }

    @Test func aPhoneThatCannotRecogniseAnythingStopsTrying() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let phone = Phone(saved: photos.map(\.assetID), recognises: false)
        await look(at: photos, on: phone)
        #expect(phone.looked == 3)
        #expect(await archive.photos(of: owner).isEmpty)
    }

    @Test func nothingIsKeptForSomebodyWhoLeftMeanwhile() async {
        defer { try? FileManager.default.removeItem(at: archive.directoryURL) }
        let before = await archive.purgeCount()
        await archive.clearAll()
        await look(at: photos, on: Phone(saved: photos.map(\.assetID)), unlessPurgedSince: before)
        #expect(await archive.photos(of: owner).isEmpty)
    }

    private func look(
        at photos: [CouplePhoto], on phone: Phone, isOnWiFi: Bool = true, unlessPurgedSince purgeCount: Int? = nil
    ) async {
        let reader = PhotoContentsReader(
            archive: archive, load: { phone.file($0, fetches: $1) }, recognise: { _ in try phone.look() },
            mayFetch: { isOnWiFi }
        )
        let current = await archive.purgeCount()
        for await _ in reader.read(photos, of: owner, unlessPurgedSince: purgeCount ?? current) {}
    }
}

private final class Phone: Sendable {
    private let counts = Mutex((looked: 0, fetched: 0))
    private let saved: Set<UUID>
    private let recognises: Bool

    init(saved: [UUID], recognises: Bool = true) {
        self.saved = Set(saved)
        self.recognises = recognises
    }

    var looked: Int { counts.withLock(\.looked) }
    var fetched: Int { counts.withLock(\.fetched) }

    func file(_ photo: CouplePhoto, fetches: Bool) -> Data? {
        if saved.contains(photo.assetID) { return Data() }
        guard fetches else { return nil }
        counts.withLock { $0.fetched += 1 }
        return Data()
    }

    func look() throws -> PhotoContents {
        counts.withLock { $0.looked += 1 }
        guard recognises else { throw CocoaError(.featureUnsupported) }
        return PhotoContents(things: ["beach"])
    }
}
