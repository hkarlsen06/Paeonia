#if DEBUG
import Foundation
import PencilKit

/// Delays independent Home reads while keeping the production root and local stores.
struct DeveloperHomeLaunchTiming {
    let location: Duration
    let question: Duration
    let calendar: Duration
    /// The partner has sharing on, but their first place arrives this long after `location`,
    /// as when a couple comes back and the partner's phone sends where it is. Nil sends
    /// both places at `location`.
    var partnerLocationLater: Duration?
    /// When the partner's drawing reaches the Home tile. Nil leaves the tile on the
    /// simulator's own widget files.
    var drawing: Duration?
    /// Today's question arrives already answered by both, as on a launch after answering.
    var questionIsAnswered = false
    /// When a waiting letter reaches the Mail card, as the live feed brings it. Nil starts with none.
    var mail: Duration?
    /// When a planned visit reaches the visit card, as the live feed brings it. Nil starts with none.
    var visit: Duration?
    /// When the server first says what the partner's phone has and when they were last in the app.
    var partnerStatus = Duration.zero
    /// The saved "Things to try together" card.
    var firstSteps = HomeFirstStepsProgress(isClosed: true)
    /// The person chose Reply later to the partner's first drawing.
    var hasDeferredGift = false
    /// When the server brings a question from yesterday that only the partner answered. Nil starts with none.
    var yesterdaysAnswer: Duration?

    static let duringReveal = Self(
        location: .milliseconds(40), question: .milliseconds(80), calendar: .milliseconds(120)
    )
    static let locationFirst = Self(location: .seconds(0.7), question: .seconds(1.6), calendar: .seconds(2.3))
    static let calendarFirst = Self(location: .seconds(2.3), question: .seconds(1.6), calendar: .seconds(0.7))
    static let overlapping = Self(location: .seconds(2.7), question: .seconds(1.6), calendar: .seconds(2.0))
    /// Right after the couple comes back, as recorded on a phone: the server says the partner
    /// shares before their phone has sent a place, and the streak and drawing follow.
    static let afterRestore = Self(
        location: .milliseconds(300), question: .milliseconds(500), calendar: .milliseconds(200),
        partnerLocationLater: .milliseconds(1_100), drawing: .seconds(1)
    )

    /// Each read lands on its own, 0.8 s apart, so a recording shows how each part of Home arrives.
    static let oneByOne = Self(
      location: .seconds(2.4), question: .seconds(0.8), calendar: .seconds(1.6), drawing: .seconds(4.8),
      questionIsAnswered: true, mail: .seconds(3.2), visit: .seconds(4.0)
    )

    /// The things to try and the reminder to draw back are open from before. The partner's status and
    /// their answer from yesterday come once Us shows.
    static let thingsToTry = Self(
        location: .milliseconds(40), question: .milliseconds(80), calendar: .milliseconds(120),
        partnerStatus: .seconds(4), firstSteps: HomeFirstStepsProgress(doneSteps: [.decoration, .memory, .countdown, .camera]),
        hasDeferredGift: true, yesterdaysAnswer: .seconds(8)
    )

    /// `-paeonia-scenario-partner-place here|off` puts Robin beside Alex, or without a place on the map.
    func seedMap(
        visibility: InMemoryLocationVisibilityRepository,
        ownLocation: InMemoryOwnLocationSnapshotRepository,
        partnerLocated: Bool = true
    ) async throws {
        let owner = DeveloperScenarioFixture.currentUserID
        let couple = DeveloperScenarioFixture.coupleID
        let now = Date()
        let place = UserDefaults.standard.string(forKey: "paeonia-scenario-partner-place")
        let partnerLocated = partnerLocated && place != "off"
        let partnerPoint = place == "here"
            ? LocationPoint(latitude: 59.9139, longitude: 10.7522, capturedAt: now)
            : LocationPoint(latitude: 59.94, longitude: 10.79, capturedAt: now)
        try await ownLocation.save(OwnLocationSnapshot(
            ownerUserID: owner, coupleID: couple,
            location: LocationPoint(latitude: 59.9139, longitude: 10.7522, capturedAt: now),
            source: .foregroundOpen, pendingOperationID: nil, updatedAt: now
        ))
        try await visibility.save(LocationVisibilitySnapshot(
            ownerUserID: owner, coupleID: couple, viewerUserID: owner,
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            visibilityState: partnerLocated ? .visible : .notSharing,
            viewerSharingEnabled: true, partnerSharingEnabled: place != "off",
            partnerLocation: partnerLocated ? partnerPoint : nil,
            partnerLocationIsStale: false, updatedAt: now, refreshedAt: now
        ))
    }
}

/// The Mail and visit caches of a launch that fills them late, as their live feeds do: they
/// save what the server sent and post a store change, and the view models read it again.
struct DeveloperHomeLaunchArrivals {
    let mail = DeveloperMailCache(MailSnapshot())
    let visits = InMemoryVisitsCache()

    func deliver(_ timing: DeveloperHomeLaunchTiming) async {
        async let mail: Void = deliverMail(after: timing.mail)
        async let visit: Void = deliverVisit(after: timing.visit)
        _ = await (mail, visit)
    }

    private func deliverMail(after delay: Duration?) async {
        guard let delay, (try? await Task.sleep(for: delay)) != nil else { return }
        let owner = DeveloperScenarioFixture.currentUserID
        await mail.save(DeveloperMailFixture.snapshot(of: DeveloperMailFixture.letters()), ownerUserID: owner)
        LocalStoreChanges.post(.mail, ownerUserID: owner)
    }

    private func deliverVisit(after delay: Duration?) async {
        guard let delay, (try? await Task.sleep(for: delay)) != nil else { return }
        let owner = DeveloperScenarioFixture.currentUserID
        await visits.store(VisitsLocalState(visits: DeveloperVisitsFixture.planned()), ownerUserID: owner)
        LocalStoreChanges.post(.visits, ownerUserID: owner)
    }
}

/// The Home tile's drawing in a folder of the scenario's own, so the simulator's widget is untouched.
/// It goes through the app's sync. The canvas starts cleared, as after the couple parted, and a
/// push to the restore screen starts a sync that the server refuses, since there is no couple yet.
struct DeveloperHomeDrawing {
    let directory: URL
    let revisionID = UUID()
    let author: UUID
    private let server: DeveloperHomeDrawingServer
    private let sync: WidgetCanvasSyncService
    private let defaults = UserDefaults(suiteName: "DeveloperHomeDrawing") ?? .standard
    private static let identity = WidgetSyncIdentity(
        currentUserID: DeveloperScenarioFixture.currentUserID, currentDisplayName: nil, partnerDisplayName: "Robin"
    )

    init(author: UUID = DeveloperScenarioFixture.partnerUserID) {
        self.author = author
        server = DeveloperHomeDrawingServer(
            heart: DeveloperPostPairingFixture.heart().dataRepresentation(), author: author, revisionID: revisionID
        )
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeveloperHomeDrawing-\(UUID().uuidString)", isDirectory: true)
        WidgetCanvasSyncService.clearPersistedState(defaults: defaults)
        sync = WidgetCanvasSyncService(
            gateway: server,
            localStore: WidgetCanvasService(
                appGroupContainerURL: directory,
                canonicalDrawingURL: directory.appendingPathComponent("current.pkdrawing"),
                reloader: NoWidgetReload(),
                sharedDefaults: nil
            ),
            downloader: server,
            pendingStore: WidgetPendingUploadStore(defaults: defaults),
            defaults: defaults
        )
    }

    var loader: HomeWidgetPreviewLoader { HomeWidgetPreviewLoader(containerURL: directory, defaults: defaults) }

    /// A push reaches the restore screen, and its sync fails.
    func syncWhileApart() async {
        await sync.sync(identity: Self.identity)
    }

    /// The couple is back, and the sync fetches the partner's heart, which tells the open tile
    /// to read it again.
    func syncAfterRestore() async {
        await server.bringCoupleBack()
        await sync.sync(identity: Self.identity)
    }

    /// The drawing is on the tile, and the server has named it, so the tile can show or take a reaction.
    func showWithReactions() async {
        await syncAfterRestore()
        LatestWidgetDrawing.shared.record(revisionID: revisionID, authorUserID: author)
    }

    private struct NoWidgetReload: WidgetTimelineReloading {
        // swiftlint:disable:next async_without_await
        func reloadWidget() async {}
    }
}

/// The server's side of the scenario's drawing. It refuses the canvas until the couple is back,
/// as the real one does for a person with no couple, then names the heart `author` drew.
private actor DeveloperHomeDrawingServer {
    private let heart: Data
    private let author: UUID
    private let revisionID: UUID
    private var coupleIsBack = false

    init(heart: Data, author: UUID, revisionID: UUID) {
        self.heart = heart
        self.author = author
        self.revisionID = revisionID
    }

    func bringCoupleBack() { coupleIsBack = true }
}

extension DeveloperHomeDrawingServer: WidgetCanvasGateway, WidgetPayloadDownloading {
    func getCanvasState() throws -> WidgetCanvasState? {
        guard coupleIsBack else { throw WidgetCanvasGatewayError.emptyResponse }
        return WidgetCanvasState(
            canvasID: UUID(), activeRevisionID: revisionID,
            activeRevisionAuthorUserID: author, payloadMediaAssetID: UUID(),
            bounds: nil, revisionCreatedAt: Date(), coupleID: DeveloperScenarioFixture.coupleID
        )
    }

    func downloadPayload(_: WidgetDrawingReference, using _: any WidgetPayloadDownloading) -> Data? { heart }

    func download(from _: URL) -> Data { heart }

    func getOrCreateCanvas() throws -> WidgetCanvasReference { throw WidgetCanvasGatewayError.emptyResponse }
    func reserveDrawingUpload(
        coupleID _: UUID, canvasID _: UUID, revisionID _: UUID, operation _: SyncClientOperation
    ) throws -> MediaUploadReservation { throw WidgetCanvasGatewayError.emptyResponse }
    func uploadPayload(reservation _: MediaUploadReservation, data _: Data) throws -> String {
        throw WidgetCanvasGatewayError.emptyResponse
    }
    func finalizeDrawingUpload(_: WidgetDrawingFinalizeInput, operation _: SyncClientOperation) throws {
        throw WidgetCanvasGatewayError.emptyResponse
    }
    func submitRevision(
        _: WidgetDrawingRevisionSubmission, operation _: SyncClientOperation
    ) throws -> WidgetDrawingRevisionResult { throw WidgetCanvasGatewayError.emptyResponse }
    func listRevisions(
        canvasID _: UUID, limit _: Int, createdBefore _: Date?, createdBeforeRevisionID _: UUID?
    ) -> [WidgetDrawingRevisionSummary] { [] }
}

actor DeveloperDelayedStartedOnService {
    let base: any RelationshipStartedOnDataServicing
    let delay: Duration

    init(base: any RelationshipStartedOnDataServicing, delay: Duration) {
        self.base = base
        self.delay = delay
    }
}

extension DeveloperDelayedStartedOnService: RelationshipStartedOnDataServicing {
    func loadStartedOn(ownerUserID: UUID) async throws -> RelationshipStartedOnLocalState {
        try await Task.sleep(for: delay)
        return try await base.loadStartedOn(ownerUserID: ownerUserID)
    }

    func setStartedOn(_ startedOn: PairingStartDate, ownerUserID: UUID, operation: SyncClientOperation) async throws {
        try await base.setStartedOn(startedOn, ownerUserID: ownerUserID, operation: operation)
    }
}
#endif
