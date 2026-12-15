import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

struct WidgetCanvasLiveFeedTests {
    /// Each test reads with its own verified pair: `me` is Alice, and the partner draws as Bob.
    private let keys = LiveFeedKeys()
    private let me: UUID
    private let couple: UUID

    init() throws {
        let identity = try keys.alice.requireIdentity()
        me = identity.userID
        couple = try #require(identity.coupleID)
    }

    private func makeEnv(couple: UUID?, descriptions: (any WidgetDrawingDescriptionCaching)? = nil) -> Env {
        Env(me: me, couple: couple, reader: keys.alice, partner: keys.bob, descriptions: descriptions)
    }

    @Test func syncsOnlyWhenTheRevisionDiffersFromTheLastSynced() async {
        let env = makeEnv(couple: couple)
        let revisionA = UUID()
        let revisionB = UUID()
        env.lastSynced.mutate { $0 = revisionA.uuidString }
        await env.start()

        env.push(revision: revisionA)
        env.push(revision: revisionB)
        #expect(await waitUntil { env.syncer.callCount == 1 })

        // The sync marks B as shown, so the same canvas arriving again does nothing.
        env.push(revision: revisionB)
        env.pushEmpty()
        let revisionC = UUID()
        env.push(revision: revisionC)
        #expect(await waitUntil { env.syncer.callCount == 2 })
        #expect(env.syncer.identities.allSatisfy { $0.currentUserID == me })
        #expect(env.syncer.identities.first?.partnerDisplayName == "Partner")
        #expect(env.transport.paths.value == ["widget:get_widget_canvas"])
        #expect(env.transport.args.value.first?["p_couple_id"] == "\"\(couple.uuidString)\"")

        await env.stop()
    }

    @Test func sameRevisionDescriptionReachesPublishedMetadataWithoutAnotherDrawingSync() async throws {
        let files = WidgetCanvasTestEnvironment()
        defer { try? FileManager.default.removeItem(at: files.containerURL.deletingLastPathComponent()) }
        let service = files.makeService(sharedDefaults: UserDefaults(suiteName: "WidgetCanvasLiveFeedTests.\(UUID())"))
        let revision = UUID()
        try await service.saveDescribedDrawing(makeNonEmptyDrawing().dataRepresentation(),
                                               canvasSize: CGSize(width: 320, height: 320), authorName: "Partner",
                                               createdAt: Date(), revisionID: revision, accessibilityText: "Original",
                                               publicationID: nil)
        let before = try files.decodePayload()
        let env = makeEnv(couple: couple, descriptions: service)
        env.lastSynced.mutate { $0 = revision.uuidString }
        await env.start()
        let wire = try env.pushSealed(revision: revision, description: "A corrected sun", version: 2_000)
        #expect(!wire.contains("A corrected sun"))
        #expect(await waitUntil { (try? files.decodePayload().accessibilityText) == "A corrected sun" })
        let after = try files.decodePayload()
        #expect(after.previews == before.previews)
        #expect(after.contentHash == before.contentHash)
        #expect(env.syncer.callCount == 0)
        await env.stop()
    }

    /// A description the server sends in the clear never reaches the widget, even when it
    /// claims a newer version, and the feed still applies the next signed description.
    @Test func aPlaintextDescriptionIsRefusedAndTheNextSealedOneStillLands() async throws {
        let files = WidgetCanvasTestEnvironment()
        defer { try? FileManager.default.removeItem(at: files.containerURL.deletingLastPathComponent()) }
        let service = files.makeService(sharedDefaults: UserDefaults(suiteName: "WidgetCanvasLiveFeedTests.\(UUID())"))
        let revision = UUID()
        try await service.saveDescribedDrawing(makeNonEmptyDrawing().dataRepresentation(),
                                               canvasSize: CGSize(width: 320, height: 320), authorName: "Partner",
                                               createdAt: Date(), revisionID: revision, accessibilityText: "Original",
                                               publicationID: nil)
        let env = makeEnv(couple: couple, descriptions: service)
        env.lastSynced.mutate { $0 = revision.uuidString }
        await env.start()

        try env.pushPlaintext(revision: revision, description: "A replaced sun", version: 3_000)
        _ = try env.pushSealed(revision: revision, description: "A corrected sun", version: 2_000)

        #expect(await waitUntil { (try? files.decodePayload().accessibilityText) == "A corrected sun" })
        #expect(env.syncer.callCount == 0)
        await env.stop()
    }

    @Test func neverRunsTwoSyncsAtOnce() async {
        let env = makeEnv(couple: couple)
        env.syncer.onSync = nil
        env.syncer.holdSyncs()
        await env.start()

        env.push(revision: UUID())
        #expect(await waitUntil { env.syncer.callCount == 1 })
        env.push(revision: UUID())
        env.push(revision: UUID())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(env.syncer.callCount == 1)

        env.syncer.releaseSyncs()
        #expect(await waitUntil { env.syncer.callCount == 3 })
        #expect(env.syncer.maxConcurrent == 1)

        await env.stop()
    }

    @Test func stopsSyncingAfterCancel() async {
        let env = makeEnv(couple: couple)
        await env.start()
        env.push(revision: UUID())
        #expect(await waitUntil { env.syncer.callCount == 1 })

        await env.stop()
        env.push(revision: UUID())
        try? await Task.sleep(for: .milliseconds(50))

        #expect(env.syncer.callCount == 1)
    }

    @Test func returnsAtOnceWithoutAnActiveCouple() async {
        let env = makeEnv(couple: nil)

        await env.feed.run(session: env.session, live: env.live)

        #expect(env.transport.paths.value.isEmpty)
    }

    /// Each change a server could make to a sealed canvas row is refused: nothing is recorded as the
    /// latest drawing and nothing syncs. The next untouched row still records the partner's drawing.
    @Test(arguments: WidgetCanvasTamper.allCases)
    func aTamperedCanvasIsRefusedAndTheNextSealedOneStillRecords(_ tamper: WidgetCanvasTamper) async throws {
        let env = makeEnv(couple: couple)
        let revision = UUID()
        env.lastSynced.mutate { $0 = revision.uuidString }
        await env.start()

        try env.pushSealed(revision: revision, description: "A sun", version: 1_000, tamper: tamper)
        try env.pushSealed(revision: revision, description: "A sun", version: 1_000)

        let partner = try keys.bob.requireIdentity().userID
        #expect(await waitUntil { !env.recorded.value.isEmpty })
        #expect(env.recorded.value == [RecordedDrawing(revision: revision, author: partner)])
        #expect(env.syncer.callCount == 0)
        await env.stop()
    }

    /// The partner's drawing, sealed under a relationship key this phone lacks, clears the drawing
    /// the app shows reactions for and runs a fresh sync, even though its revision was the last synced.
    @MainActor
    @Test func aDrawingUnderAMissingEarlierKeyClearsTheLatestDrawingAndSyncsAgain() async throws {
        let revision = UUID()
        let partner = try keys.bob.requireIdentity().userID
        let latest = LatestWidgetDrawing()
        latest.record(revisionID: revision, authorUserID: partner)
        let env = Env(
            me: me, couple: couple, reader: keys.aliceWithoutTheEarlierKey(), partner: keys.bob, latest: latest
        )
        env.lastSynced.mutate { $0 = revision.uuidString }
        await env.start()

        let wire = try env.pushSealed(revision: revision, description: "A sun", version: 1_000)
        #expect(!wire.contains("A sun"))

        #expect(await waitUntil { env.syncer.callCount == 1 })
        #expect(env.recorded.value == [RecordedDrawing(revision: nil, author: nil)])
        #expect(latest.revisionID == nil && latest.authorUserID == nil)
        #expect(latest.reactionTarget(showing: revision.uuidString, currentUserID: me) == nil)
        await env.stop()
    }

    /// A lock ends the canvas subscription. The row that arrives with it is neither recorded nor synced.
    @Test func aLockEndsTheFeedWithoutRecordingOrSyncing() async throws {
        let env = makeEnv(couple: couple)
        await env.start()

        keys.alice.lock()
        try env.pushSealed(revision: UUID(), description: "A sun", version: 1_000)

        #expect(await waitUntil { env.finished.value })
        #expect(env.recorded.value.isEmpty)
        #expect(env.syncer.callCount == 0)
    }
}

/// What a server could change in a canvas row whose drawing the partner sealed.
enum WidgetCanvasTamper: String, CaseIterable, Sendable {
    /// The server claiming the drawing can't be read here, which only this phone may decide.
    case serverMarkedUnreadable
    /// An author who is not a member of the couple.
    case strangerAuthor
    /// The reader named as the author of the partner's drawing.
    case readerNamedAsAuthor
    /// Another couple's canvas.
    case otherCouple
    /// The drawing and its description moved to another revision.
    case otherRevision

    func apply(to row: inout [String: Any], reader: UUID) {
        switch self {
        case .serverMarkedUnreadable: row["unreadable"] = true
        case .strangerAuthor: row["active_revision_author_user_id"] = UUID().uuidString.lowercased()
        case .readerNamedAsAuthor: row["active_revision_author_user_id"] = reader.uuidString.lowercased()
        case .otherCouple: row["couple_id"] = UUID().uuidString.lowercased()
        case .otherRevision: row["active_revision_id"] = UUID().uuidString.lowercased()
        }
    }
}

private struct RecordedDrawing: Equatable {
    let revision: UUID?
    let author: UUID?
}

private final class Env: @unchecked Sendable {
    let transport = FeedTransport()
    let syncer = SyncSpy()
    let lastSynced = LockedBox<String?>(nil)
    /// What the feed reported as the couple's latest drawing, oldest first.
    let recorded = LockedBox<[RecordedDrawing]>([])
    let finished = LockedBox(false)
    let session: SyncSession
    let live: LiveQueryService
    let feed: WidgetCanvasLiveFeed
    private var task: Task<Void, Never>?

    /// Draws and describes the partner's revisions.
    private let partner: PaeoniaEncryption
    private let me: UUID

    init(
        me: UUID, couple: UUID?, reader: PaeoniaEncryption, partner: PaeoniaEncryption,
        descriptions: (any WidgetDrawingDescriptionCaching)? = nil, latest: LatestWidgetDrawing? = nil
    ) {
        self.partner = partner
        self.me = me
        session = SyncSession(userID: me, activeCoupleID: couple, relationshipCoupleID: couple)
        live = LiveQueryService(transport: transport, encryption: reader)
        let lastSynced = lastSynced
        let syncer = syncer
        syncer.onSync = { revision in lastSynced.mutate { $0 = revision } }
        feed = WidgetCanvasLiveFeed(
            syncer: syncer, descriptions: descriptions,
            lastSyncedRevisionID: { lastSynced.value },
            storedIdentity: {
                WidgetSyncIdentity(currentUserID: nil, currentDisplayName: "Me", partnerDisplayName: "Partner")
            },
            hasPendingUpload: { false },
            recordLatestDrawing: { [recorded] revision, author in
                recorded.mutate { $0.append(RecordedDrawing(revision: revision, author: author)) }
                guard let latest else { return }
                await MainActor.run { latest.record(revisionID: revision, authorUserID: author) }
            }
        )
        syncer.latestRevision = { [transport] in transport.lastRevision.value }
    }

    func start() async {
        task = Task { [feed, session, live, finished] in
            await feed.run(session: session, live: live)
            finished.mutate { $0 = true }
        }
        _ = await waitUntil { [transport] in !transport.paths.value.isEmpty }
    }

    func stop() async {
        task?.cancel()
        await task?.value
    }

    /// A canvas row without a drawing payload, which carries no geometry or description.
    func push(revision: UUID) {
        send(["canvas_id": UUID().uuidString.lowercased(), "active_revision_id": revision.uuidString.lowercased()],
             revision: revision)
    }

    /// The row the server returns after the partner edits the description of `revision`:
    /// geometry and text sealed on the partner's phone by the production widget sealing.
    /// `tamper` changes the row on its way, as a compromised server could. Returns the JSON sent.
    @discardableResult
    func pushSealed(
        revision: UUID, description: String, version: Int64, tamper: WidgetCanvasTamper? = nil
    ) throws -> String {
        let author = try partner.requireIdentity()
        let mediaID = UUID()
        let geometry = WidgetDrawingGeometry(
            x: 0, y: 0, width: 1, height: 1, canvasSide: 320, strokeCount: 1, pointCount: 2
        )
        let bounds = try SealedWidgetBounds.seal(
            geometry, description: description,
            scope: .init(mediaID: mediaID, revisionID: revision, author: author.userID, personal: false),
            operation: UUID(), encryption: partner
        )
        let sealed: [String: Any] = ["sealed": bounds.sealed, "accessibilityText": bounds.accessibilityText ?? NSNull()]
        var row = try drawingRow(revision: revision, mediaID: mediaID, bounds: sealed, version: version)
        tamper?.apply(to: &row, reader: me)
        return send(row, revision: revision)
    }

    /// The same row with the description in the clear, as a legacy or tampered server would send it.
    func pushPlaintext(revision: UUID, description: String, version: Int64) throws {
        let bounds: [String: Any] = [
            "x": 0, "y": 0, "width": 1, "height": 1, "canvasSide": 320, "accessibilityText": description,
        ]
        send(try drawingRow(revision: revision, mediaID: UUID(), bounds: bounds, version: version), revision: revision)
    }

    private func drawingRow(
        revision: UUID, mediaID: UUID, bounds: [String: Any], version: Int64
    ) throws -> [String: Any] {
        let author = try partner.requireIdentity()
        return [
            "canvas_id": UUID().uuidString.lowercased(), "active_revision_id": revision.uuidString.lowercased(),
            "active_revision_author_user_id": author.userID.uuidString.lowercased(),
            "payload_media_asset_id": mediaID.uuidString.lowercased(),
            "couple_id": try #require(author.coupleID).uuidString.lowercased(),
            "bounds": bounds, "revision_description_version": version,
        ]
    }

    /// Sends one canvas row. `revision` is what the sync spy marks as shown.
    @discardableResult
    private func send(_ row: [String: Any], revision: UUID) -> String {
        transport.lastRevision.mutate { $0 = revision.uuidString }
        let data = (try? JSONSerialization.data(withJSONObject: [row])) ?? Data()
        let json = String(data: data, encoding: .utf8) ?? ""
        transport.send(json)
        return json
    }

    func pushEmpty() {
        transport.send("[]")
    }
}

private final class FeedTransport: LiveQueryTransport, @unchecked Sendable {
    let paths = LockedBox<[String]>([])
    let args = LockedBox<[[String: String]]>([])
    let lastRevision = LockedBox<String?>(nil)
    private let continuation = LockedBox<AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation?>(nil)

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        paths.mutate { $0.append(path) }
        self.args.mutate { $0.append(args) }
        return AsyncThrowingStream { continuation in
            self.continuation.mutate { $0 = continuation }
        }
    }

    func send(_ json: String) {
        continuation.value?.yield(.value(Data(json.utf8)))
    }
}

/// Records calls and, like the real service, marks the revision it saw as shown.
private final class SyncSpy: WidgetCanvasSyncing, @unchecked Sendable {
    private let state = LockedBox(State())
    var onSync: (@Sendable (String?) -> Void)?
    var latestRevision: (@Sendable () -> String?)?

    private struct State {
        var identities: [WidgetSyncIdentity] = []
        var running = 0
        var maxConcurrent = 0
        var held = false
    }

    var callCount: Int { state.value.identities.count }
    var identities: [WidgetSyncIdentity] { state.value.identities }
    var maxConcurrent: Int { state.value.maxConcurrent }

    func holdSyncs() { state.mutate { $0.held = true } }
    func releaseSyncs() { state.mutate { $0.held = false } }

    func sync(identity: WidgetSyncIdentity) async {
        state.mutate {
            $0.identities.append(identity)
            $0.running += 1
            $0.maxConcurrent = max($0.maxConcurrent, $0.running)
        }
        while state.value.held {
            try? await Task.sleep(for: .milliseconds(5))
        }
        onSync?(latestRevision?())
        state.mutate { $0.running -= 1 }
    }

    func hideForPrivacy() {}
    func clearForPrivacy() {}
}
