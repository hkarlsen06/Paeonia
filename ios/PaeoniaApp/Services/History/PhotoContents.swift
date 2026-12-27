import Foundation
import Vision

/// A photo the couple shared, with what loading it takes.
nonisolated struct CouplePhoto: Hashable, Sendable {
    let assetID: UUID
    let context: MediaReadContext
}

/// What this phone recognised in a photo, so Search finds one nobody wrote about. Only Search reads it.
nonisolated struct PhotoContents: Codable, Equatable, Sendable {
    /// The recogniser's names for the things in it, such as "sunset_sunrise" and "birthday_cake", surest
    /// first. `PhotoNames` has the words people use for them.
    var things: [String] = []
    /// The writing in it, such as a sign, a menu or a screenshot.
    var text: String?

    private static let mostThings = 30
    private static let mostText = 1_000

    /// Asks Apple's image recognition, which runs on the phone and sends nothing anywhere. It names
    /// kinds of things. It does not look for faces and does not tell who somebody is.
    @concurrent
    static func of(_ photo: Data) async throws -> PhotoContents {
        let handler = ImageRequestHandler(photo)
        var reading = RecognizeTextRequest()
        reading.recognitionLanguages = [Locale.Language(identifier: "nb-NO"), Locale.Language(identifier: "en-US")]
        let found = try await handler.perform(ClassifyImageRequest())
        let lines = try await handler.perform(reading)
        // Six of ten photos given a name at this confidence do show that thing. A search puts the ones
        // with more of what was typed first, so a wrong name costs less than a missing one. A broad name
        // such as "animal" would then stick to most photos, so nine of ten have to be right.
        let sure = found.filter {
            $0.hasMinimumRecall(0.01, forPrecision: PhotoNames.isBroad($0.identifier) ? 0.9 : 0.6)
        }
        return PhotoContents(things: sure.prefix(mostThings).map(\.identifier), text: text(of: lines))
    }

    private static func text(of lines: [RecognizedTextObservation]) -> String? {
        let sure = lines.compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }.map(\.string)
        let text = sure.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(mostText))
    }
}

/// Looks through the couple's photos for Search while it is open. It starts with the photos already on
/// the phone. A photo that is not is fetched only over Wi-Fi, a few each time Search opens, and stays
/// on the phone like any photo somebody looked at. It is not told what is searched for.
nonisolated struct PhotoContentsReader: Sendable {
    /// The photo's file. With `fetches` false, only when it is on the phone already.
    typealias Load = @Sendable (_ photo: CouplePhoto, _ fetches: Bool) async -> Data?

    var archive = HistoryArchive.shared
    var load: Load = Self.file
    var recognise: @Sendable (Data) async throws -> PhotoContents = PhotoContents.of
    var mayFetch: @Sendable () async -> Bool = Self.isOnWiFi

    /// Search looks again when older history arrives. Both reads share one limit until Search closes.
    private let downloads = Downloads()

    private actor Downloads {
        private var remaining = 40

        func takeOne() -> Bool {
            guard remaining > 0, !Task.isCancelled else { return false }
            remaining -= 1
            return true
        }
    }

    private static let photosPerSave = 20
    /// After this many in a row the phone can't recognise anything right now.
    private static let mostFailures = 3

    /// Looks at the photos it has not looked at yet, in order. Each element says that Search can find
    /// more of them. It stops when the caller stops listening.
    func read(
        _ photos: [CouplePhoto], of owner: HistoryArchive.Owner, unlessPurgedSince purgeCount: Int
    ) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task(priority: .utility) {
                await run(photos, of: owner, unlessPurgedSince: purgeCount) { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        _ photos: [CouplePhoto], of owner: HistoryArchive.Owner, unlessPurgedSince purgeCount: Int,
        onSave: () -> Void
    ) async {
        let saved = await archive.photos(of: owner)
        // What was read in a photo goes when the photo does.
        let shown = Set(photos.map(\.assetID))
        var seen = saved.filter { shown.contains($0.key) }
        var unsaved = seen.count == saved.count ? 0 : 1
        var failures = 0

        func save() async {
            guard unsaved > 0 else { return }
            unsaved = 0
            await archive.save(seen, of: owner, unlessPurgedSince: purgeCount)
            onSave()
        }

        func add(_ photo: CouplePhoto, _ file: Data) async {
            guard let contents = try? await recognise(file) else {
                failures += 1
                return
            }
            failures = 0
            seen[photo.assetID] = contents
            unsaved += 1
            if unsaved >= Self.photosPerSave { await save() }
        }

        var elsewhere: [CouplePhoto] = []
        for photo in photos where seen[photo.assetID] == nil {
            guard !Task.isCancelled, failures < Self.mostFailures else { break }
            if let file = await load(photo, false) { await add(photo, file) } else { elsewhere.append(photo) }
        }
        await save()
        for photo in elsewhere {
            guard !Task.isCancelled, failures < Self.mostFailures,
                  await mayFetch(), await downloads.takeOne() else { break }
            if let file = await load(photo, true) { await add(photo, file) }
        }
        await save()
    }

    // MARK: - The app's own files

    private static func file(_ photo: CouplePhoto, fetches: Bool) async -> Data? {
        if let onPhone = await DailyAnswerMediaImageService.shared?.savedImageData(
            for: photo.assetID, context: photo.context
        ) { return onPhone }
        guard let memories = MemoryMediaImageService.shared else { return nil }
        if let onPhone = await memories.savedImageData(for: photo.assetID, context: photo.context) { return onPhone }
        guard fetches else { return nil }
        // The phone can leave Wi-Fi while it waits for the signed link or the photo itself.
        return await memories.imageData(for: photo.assetID, context: photo.context) { request in
            var request = request
            request.allowsCellularAccess = false
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
            return try await EncryptedMediaDownload.network(request)
        }
    }

    /// Neither mobile data nor Low Data Mode nor Low Power Mode.
    private static func isOnWiFi() async -> Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        return await NetworkPathSnapshot.isUnmetered()
    }
}
