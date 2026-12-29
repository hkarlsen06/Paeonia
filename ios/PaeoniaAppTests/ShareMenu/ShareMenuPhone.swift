import AVFoundation
import Foundation
import Synchronization
import UIKit
@testable import PaeoniaApp

/// A phone with the share menu's folder and keychain items, and the app's outbox and memories.
@MainActor
final class ShareMenuPhone {
    var account: CameraSender.Account
    let root = FileManager.default.temporaryDirectory.appending(path: "Share-\(UUID().uuidString)")
    let store: ShareMenuStore
    let outbox: SwiftDataPendingSyncOperationRepository
    let memories: SwiftDataMemoryRecordRepository
    private let defaults: UserDefaults
    private let suite = "share-menu-\(UUID().uuidString)"
    private(set) lazy var inbox = ShareInbox(
        store: store, makeSender: { [weak self] in self?.openDatabase() }, defaults: defaults,
        isOnScreen: { [weak self] in self?.isOnScreen == true })
    var isOnScreen = true
    /// False from a restart until the phone is unlocked.
    var canReadDatabase = true
    private(set) var databaseOpenings = 0
    /// The parcels iOS no longer starts the app for.
    var stoppedWaking: Set<UUID> { stopped.parcels.withLock { $0 } }
    private let stopped = Stopped()
    private final class Stopped: Sendable { let parcels = Mutex<Set<UUID>>([]) }
    /// The launch sweep takes the opened videos away while the app copies them, as a full phone would also stop it.
    var losesItsFiles = false

    init(account: CameraSender.Account) throws {
        self.account = account
        let id = UUID().uuidString
        store = ShareMenuStore(
            folder: ShareFolder(root: root),
            key: ShareKeychainItem(
                service: "test.key.\(id)", group: ShareKey.item.group, accessible: ShareKey.item.accessible),
            door: ShareKeychainItem(
                service: "test.door.\(id)", group: ShareKeychainItem.door.group,
                accessible: ShareKeychainItem.door.accessible),
            stopWaking: { [stopped] parcel in _ = stopped.parcels.withLock { $0.insert(parcel) } })
        let container = try PaeoniaLocalStore(inMemory: true).container
        outbox = SwiftDataPendingSyncOperationRepository(container: container)
        memories = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        defaults = UserDefaults(suiteName: suite) ?? .standard
        try openDoor()
    }

    func erase() {
        try? store.removeAll()
        defaults.removePersistentDomain(forName: suite)
    }

    private func openDatabase() -> CameraSender? {
        databaseOpenings += 1
        return canReadDatabase ? sender : nil
    }

    private var sender: CameraSender {
        let chats = InMemoryThreadChatCache()
        return CameraSender(
            outbox: outbox, memories: memories,
            chats: ThreadChatService(
                gateway: ChatTestGateway(threadID: UUID(), messageID: UUID()), cache: chats,
                pendingOperationStore: outbox),
            chatCache: chats, imageCache: MemoryTestImageCache(), operationProvider: SweepingOperations(phone: self),
            currentAccount: { [weak self] in self?.account }
        )
    }

    // MARK: - The app

    func openDoor() throws { try store.open(for: account, questions: [], startsApp: true) }

    @discardableResult
    func takeIn(hasSettled: Bool = false, now: Date = .now) async -> Bool {
        await inbox.takeIn(for: account, hasSettled: hasSettled, now: now)
    }

    /// The app closes in the middle of a try, so nothing ends it.
    func closeInTheMiddle() {
        for parcel in waiting { _ = ShareTry(parcel.parcel, in: ShareFolder(root: root), isOnScreen: isOnScreen) }
    }

    /// The person is told once.
    func tellsOfSomethingLost() -> Bool { ShareFolder(root: root).takeLost() }

    /// The app's own purge, in a launch of its own.
    func purge(_ scope: LocalPrivacyPurgeScope) async throws {
        let media = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: media) }
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: media, shareMenu: store)
        guard await fixture.purger.purge(ownerUserID: account.userID, scope: scope) == .completed else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func forgetTaken() { defaults.removePersistentDomain(forName: suite) }

    func queued() async throws -> [PendingSyncOperationSnapshot] {
        try await outbox.readyOperations(ownerUserID: account.userID, limit: 100, now: .distantFuture)
    }

    func messages() async throws -> [PendingChatContent] { try await queued().compactMap { PendingChatContent($0) } }

    func uploads(of kind: SyncPendingOperationKind) async throws -> [MemoryQueuedUpload] {
        try await queued().filter { $0.operationKind == kind }.flatMap { MemoryQueuedUploads.uploads(in: $0) }
    }

    // MARK: - The share menu

    func readDoor() throws -> ShareDoor {
        guard let data = try store.door.read() else { throw CocoaError(.fileNoSuchFile) }
        return try JSONDecoder().decode(ShareDoor.self, from: data)
    }

    func share(
        photos: Int, with link: String? = nil, to places: [SharedParcel.Place], title: String = "",
        at date: Date = .now, through door: ShareDoor? = nil
    ) async throws {
        let pictures = (0..<photos).map(Self.photo)
        try await share(
            text: link, items: pictures.map { _ in .photo }, to: places, title: title, at: date, through: door
        ) { index, sealer in
            try sealer.append(pictures[index])
        }
    }

    func shareVideo(seconds: Double = 1, to places: [SharedParcel.Place]) async throws {
        let original = try await Self.video(seconds: seconds)
        defer { try? FileManager.default.removeItem(at: original) }
        let limit = SharedParcel(id: UUID(), sharedAt: .now, places: places).videoLimit
        try await share(items: [.video], to: places) { _, sealer in
            try await VideoTranscoder.transcode(original, maxDurationMs: limit.rawValue) { try sealer.append($0) }
        }
    }

    func share(text: String, at date: Date = .now) async throws {
        try await share(text: text, items: [], to: [.justUs], at: date) { _, _ in }
    }

    func share(
        text: String? = nil, items: [SharedParcel.Item], to places: [SharedParcel.Place], title: String = "",
        at date: Date = .now, through door: ShareDoor? = nil,
        _ fill: @Sendable (Int, ShareSeal.Sealer) async throws -> Void
    ) async throws {
        var parcel = SharedParcel(id: UUID(), sharedAt: date, places: places)
        parcel.memoryTitle = title
        parcel.text = text
        parcel.items = items
        let writer = ParcelWriter(parcel: parcel, door: try door ?? readDoor(), folder: ShareFolder(root: root))
        try await writer.handOver(fill)
    }

    // MARK: - The app group

    var waiting: [ShareFolder.Ready] { ShareFolder(root: root).readyParcels() }

    /// Every file, however deep.
    var files: [URL] {
        let found = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        return (found?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    func copyWaiting() throws -> (name: String, copy: URL) {
        guard let folder = waiting.first?.folder else { throw CocoaError(.fileNoSuchFile) }
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: folder, to: copy)
        return (folder.lastPathComponent, copy)
    }

    func putBack(_ parcel: (name: String, copy: URL)) throws {
        let ready = root.appending(path: "ready")
        try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: parcel.copy, to: ready.appending(path: parcel.name))
    }

    // MARK: - Trouble

    /// Runs between two places of the same parcel, which is when a file can go away.
    private final class SweepingOperations: SyncClientOperationProviding {
        private let base = MemoryTestOperationProvider()
        private weak var phone: ShareMenuPhone?

        init(phone: ShareMenuPhone) { self.phone = phone }

        func makeOperation() -> SyncClientOperation {
            if let phone, phone.losesItsFiles {
                for parcel in phone.waiting {
                    try? FileManager.default.removeItem(
                        at: VideoPreparation.workingDirectoryURL().appending(path: "Share-\(parcel.parcel.uuidString)"))
                }
            }
            return base.makeOperation()
        }
    }

    // MARK: - Pictures

    /// Each one has a width of its own, so its number can be read again after the app has made it smaller.
    nonisolated static func photo(_ number: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 40 + 20 * number, height: 40)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    static func number(of data: Data?) -> Int? {
        guard let size = data.flatMap(UIImage.init)?.size, size.height > 0 else { return nil }
        return Int((size.width / size.height * 40 - 40) / 20)
    }

    static func number(_ upload: MemoryQueuedUpload) -> Int? {
        guard case let .photo(data, _, _) = upload.local else { return nil }
        return number(of: data)
    }

    /// Ten frames a second, and silence, because the last packet of sound can end after the picture.
    nonisolated static func video(seconds: Double) async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        writer.add(sound)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int((seconds * 10).rounded(.up)) {
            while !input.isReadyForMoreMediaData || !sound.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            sound.append(try silence(from: frame, until: seconds))
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 160, 120, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        sound.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 44_100))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return file
    }

    /// A tenth of a second, or what is left.
    nonisolated private static func silence(from frame: Int, until end: Double) throws -> CMSampleBuffer {
        let count = min(4_410, Int((end * 44_100).rounded()) - frame * 4_410)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { throw CocoaError(.fileWriteUnknown) }
        sound.frameLength = AVAudioFrameCount(count)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 44_100),
            presentationTimeStamp: CMTime(value: CMTimeValue(frame * 4_410), timescale: 44_100),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: count, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            bufferList: sound.audioBufferList) == noErr
        else { throw CocoaError(.fileWriteUnknown) }
        return sample
    }

    /// Reads every frame, so a piece that is missing or in the wrong place shows.
    static func frames(in file: URL) async throws -> Int {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += sample.numSamples }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return count
    }
}
