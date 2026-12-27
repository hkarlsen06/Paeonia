import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// One person's two phones, each with its own map, store and outbox, against a server that keeps
/// the same choice by the same rules as `backend/convex/lib/locationConsent.ts`.
@MainActor
@Suite(.serialized)
struct LocationSharingTwoPhonesTests {
    private let account = EncryptionFixture.Pair()

    init() { ConsentServer.reset(couple: account.couple, user: account.alice.id) }

    @Test func anOffOnTheOtherPhoneWinsOverAnOnThatWasStillLookingForAPlace() async throws {
        let (kitchen, bag) = try await phones()
        try await bag.turn(on: true)
        kitchen.gps.immediateResult = nil

        // The phone in the kitchen is offline and still shows Off.
        let tap = Task { await kitchen.map.setSharingEnabled(true) }
        await kitchen.gps.waitUntilRequested()
        try await bag.turn(on: false)
        kitchen.isOnline = true
        kitchen.gps.finish(with: .success(.somewhere))
        await tap.value

        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
        #expect(kitchen.map.mapState == .currentUnknown)
        #expect(kitchen.map.notice == .turnedOffElsewhere)
        kitchen.map.dismissNotice()
        // The switch shows the truth again, so the next tap is a new choice and counts.
        kitchen.gps.immediateResult = .success(.somewhere)
        await kitchen.map.setSharingEnabled(true)
        #expect(ConsentServer.choice.isEnabled)
        #expect(kitchen.map.notice == nil)
    }

    @Test func anOnFromBeforeARelaunchAlsoSaysThatSharingWasTurnedOff() async throws {
        let (kitchen, bag) = try await phones()
        try await bag.turn(on: true)
        await kitchen.map.setSharingEnabled(true)
        try await bag.turn(on: false)

        await kitchen.relaunch()
        #expect(kitchen.map.sharingEnabled)
        try await kitchen.reconnect()
        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
        #expect(kitchen.map.notice == .turnedOffElsewhere)
    }

    @Test func anOffWinsOverAResumeQueuedOnAPhoneWithAFastClock() async throws {
        let (kitchen, bag) = try await phones(kitchenClockAhead: 180)
        try await kitchen.turn(on: true)
        await kitchen.map.pauseSharing(until: .now + 3_600)
        try await kitchen.reconnect()
        try await bag.hear()

        await kitchen.map.resumeSharing()
        try await bag.turn(on: false)
        try await kitchen.reconnect()

        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    @Test func aPauseDoesNotTurnSharingBackOnAfterAnOffOnTheOtherPhone() async throws {
        let (kitchen, bag) = try await phones()
        try await kitchen.turn(on: true)
        try await bag.hear()
        try await bag.turn(on: false)

        await kitchen.map.pauseSharing(until: .now + 3_600)
        try await kitchen.reconnect()

        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    @Test func choicesMadeOfflineOnOnePhoneEndWithTheLastOne() async throws {
        let (kitchen, _) = try await phones()
        await kitchen.map.setSharingEnabled(true)
        let end = Date.now + 3_600
        await kitchen.map.pauseSharing(until: end)
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(ConsentServer.choice.pausedUntil != nil)
        #expect(kitchen.map.isSharingPaused)

        await kitchen.map.setSharingEnabled(false)
        await kitchen.map.setSharingEnabled(true)
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(ConsentServer.choice.pausedUntil == nil)
        #expect(kitchen.map.sharingEnabled)
    }

    @Test func anOffOnTheOtherPhoneAlsoWinsOverAnOffAndOnMadeOffline() async throws {
        let (kitchen, bag) = try await phones()
        try await kitchen.turn(on: true)
        try await bag.hear()

        await kitchen.map.setSharingEnabled(false)
        await kitchen.map.setSharingEnabled(true)
        try await bag.turn(on: false)
        try await kitchen.reconnect()

        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    @Test func aChoiceWhoseAnswerWasLostIsNotTakenForSomeoneElses() async throws {
        let (kitchen, _) = try await phones()
        await kitchen.map.setSharingEnabled(true)
        ConsentServer.losesNextAnswer()
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)

        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(kitchen.map.sharingEnabled)

        // The same for an Off with an On behind it.
        await kitchen.map.setSharingEnabled(false)
        await kitchen.map.setSharingEnabled(true)
        ConsentServer.losesNextAnswer()
        try await kitchen.reconnect()
        #expect(!ConsentServer.choice.isEnabled)
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(kitchen.map.sharingEnabled)
        #expect(kitchen.map.notice == nil)
    }

    @Test(arguments: [0, -7_200])
    func aPauseWaitsForTheOnItWasTappedAfter(clockMovedBy seconds: TimeInterval) async throws {
        let (kitchen, _) = try await phones()
        await kitchen.map.setSharingEnabled(true)
        kitchen.clockAhead = seconds
        await kitchen.map.pauseSharing(until: .now + 3_600)

        ConsentServer.refusesNextChoice()
        try await kitchen.reconnect()
        #expect(!ConsentServer.choice.isEnabled)
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(ConsentServer.choice.pausedUntil != nil)
        #expect(kitchen.map.isSharingPaused)
    }

    @Test func aPauseOnTheOtherPhoneOutlastsAnOlderShorterOneAndItsResume() async throws {
        let (kitchen, bag) = try await phones()
        await kitchen.map.setSharingEnabled(true)
        await kitchen.map.pauseSharing(until: .now + 3_600)
        await kitchen.map.resumeSharing()
        try await bag.turn(on: true)
        await bag.map.pauseSharing(until: .now + 86_400)
        try await bag.reconnect()
        let tomorrow = ConsentServer.choice.pausedUntil

        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(ConsentServer.choice.pausedUntil == tomorrow)
        #expect(tomorrow != nil)
        #expect(kitchen.map.isSharingPaused)
    }

    @Test func anOffThatLandsRightBeforeThisPhonesOffAndOnWins() async throws {
        let (kitchen, bag) = try await phones()
        try await kitchen.turn(on: true)
        try await bag.hear()
        await kitchen.map.setSharingEnabled(false)
        await kitchen.map.setSharingEnabled(true)

        ConsentServer.turnsOffBeforeNextChoice()
        try await kitchen.reconnect()
        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    @Test func anOnQueuedByAnOlderAppIsAskedForAgain() async throws {
        let (kitchen, bag) = try await phones()
        try await bag.turn(on: true)
        try await bag.turn(on: false)
        try await kitchen.hear()
        // 1.1 and earlier didn't write down which choice was on screen.
        try await kitchen.queueFromOlderApp(#"""
        {"coupleID":"\#(account.couple)","isEnabled":true,
         "consentVersion":"location-sharing-v4","source":"settings_toggle"}
        """#)
        try await kitchen.reconnect()

        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    @Test func rightAfterAnUpdateTheDatesDecide() async throws {
        let (kitchen, bag) = try await phones()
        try await bag.turn(on: true)
        // The store from the older app doesn't say which choice it shows.
        try await kitchen.hear(sayingVersion: false)
        await kitchen.map.pauseSharing(until: .now + 3_600)
        await kitchen.map.resumeSharing()
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.isSharingPaused)

        try await kitchen.hear(sayingVersion: false)
        await kitchen.map.pauseSharing(until: .now + 3_600)
        try await kitchen.reconnect()
        #expect(ConsentServer.choice.pausedUntil != nil)
        try await kitchen.hear(sayingVersion: false)
        await kitchen.map.resumeSharing()
        try await bag.hear()
        try await bag.turn(on: false)
        try await kitchen.reconnect()
        #expect(!ConsentServer.choice.isEnabled)
        #expect(!kitchen.map.sharingEnabled)
    }

    private func phones(
        kitchenClockAhead: TimeInterval = 0
    ) async throws -> (kitchen: SharingPhone, bag: SharingPhone) {
        let store = try PaeoniaLocalStore(inMemory: true)
        let kitchen = try SharingPhone(account, visibility: SwiftDataLocationVisibilityRepository(
            container: store.container, ledger: PendingSharingChoiceLedger()
        ), clockAhead: kitchenClockAhead)
        let bag = try SharingPhone(account, visibility: InMemoryLocationVisibilityRepository())
        for phone in [kitchen, bag] { try await phone.start() }
        return (kitchen, bag)
    }
}

private extension LocationPoint {
    static var somewhere: LocationPoint { LocationPoint(latitude: 59.91, longitude: 10.75, capturedAt: .now) }
}

@MainActor
private final class SharingPhone: SyncClientOperationProviding {
    let gps = ControlledLocationCapture(authorizationState: .authorized)
    private(set) var map: LocationMapViewModel!
    private let visibility: any LocationVisibilitySnapshotPersisting
    private let ownLocation = InMemoryOwnLocationSnapshotRepository()
    private let outbox = InMemoryPendingSyncOperationRepository()
    /// Sends each choice at once, as a phone with a connection does.
    var isOnline = false
    private let user: UUID
    private let couple: UUID
    private let sender: PendingSyncOperationDrainStream
    private let clientID = UUID()
    var clockAhead: TimeInterval
    private var sequence: Int64 = 0

    init(
        _ account: EncryptionFixture.Pair, visibility: any LocationVisibilitySnapshotPersisting,
        clockAhead: TimeInterval = 0
    ) throws {
        self.visibility = visibility
        user = account.alice.id
        couple = account.couple
        self.clockAhead = clockAhead
        let keys = PaeoniaEncryption.inMemory()
        keys.install(account.session(for: account.alice))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConsentServer.self]
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://consent.test")),
            session: URLSession(configuration: configuration), encryption: keys, tokenProvider: { "test" }
        )
        sender = PendingSyncOperationDrainStream(
            handlers: [
                LocationSharingPendingOperationHandler(
                    gateway: LiveLocationGateway(client: client, isSignedIn: { true }), visibilityStore: visibility
                ),
                PositionsArrive(),
            ],
            foregroundStint: { 1 }, beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        )
        gps.immediateResult = .success(.somewhere)
    }

    func makeOperation() -> SyncClientOperation {
        sequence += 1
        return SyncClientOperation(
            clientID: clientID, clientSequence: sequence, localCreatedAt: .now + clockAhead
        )
    }

    func start() async throws {
        await relaunch()
        try await hear()
    }

    func relaunch() async {
        map = LocationMapViewModel(
            visibilityStore: visibility, ownLocationStore: ownLocation,
            pendingOperationStore: outbox, operationProvider: self, locationCapture: gps
        )
        map.setLocalChangeSyncHandler { [unowned self] in
            if isOnline { await #expect(throws: Never.self) { try await send() } }
        }
        await map.configure(identity: LocationIdentity(currentUserID: user, coupleID: couple))
    }

    func turn(on: Bool) async throws {
        await map.setSharingEnabled(on)
        try await reconnect()
    }

    /// Sends what waits in the outbox, then takes the server's state as the live feed does.
    func reconnect() async throws {
        try await send()
        try await hear()
    }

    private func send() async throws {
        try await sender.push(context: SyncContext(
            session: SyncSession(userID: user, activeCoupleID: couple), reason: .manualRefresh,
            pendingOperationStore: outbox
        ))
    }

    func hear(sayingVersion: Bool = true) async throws {
        // Keeps one step of the story from sharing a millisecond with the next.
        try await Task.sleep(for: .milliseconds(5))
        var row = try PaeoniaConvexClient.decoder.decode(PartnerLocationVisibility.self, from: ConsentServer.screen())
        if !sayingVersion { row.viewerChoiceAt = nil }
        try await visibility.saveRemote(
            row.snapshot(ownerUserID: user, refreshedAt: .now),
            preservingLocalSharingChoiceIf: try await !waiting().isEmpty
        )
        await map.reload()
    }

    func queueFromOlderApp(_ payload: String) async throws {
        let operation = makeOperation()
        try await visibility.setViewerSharingEnabled(
            ownerUserID: user, coupleID: couple, isEnabled: true, updatedAt: .now
        )
        try await outbox.enqueue(PendingSyncOperationRequest(
            ownerUserID: user, operation: operation, operationKind: .updateLocationSharingPreference,
            idempotencyScope: operation.id.uuidString, requestData: Data(payload.utf8), coupleID: couple
        ))
    }

    private func waiting() async throws -> [PendingSyncOperationSnapshot] {
        try await outbox.inFlightOperations(ownerUserID: user, kind: .updateLocationSharingPreference)
    }
}

/// The positions a phone sends beside its choices don't matter here.
nonisolated private struct PositionsArrive: PendingSyncOperationHandling {
    let operationKind: SyncPendingOperationKind = .updateLatestPartnerLocation

    func send(_: PendingSyncOperationSnapshot, context _: SyncContext) -> PendingSyncOperationSendResult { .succeeded }
}

nonisolated private final class ConsentServer: URLProtocol, @unchecked Sendable {
    typealias Row = [String: Any]

    struct Choice: Sendable {
        var isEnabled = false
        var pausedUntil: String?
        var version: String?
    }

    private struct State: Sendable {
        var couple = UUID()
        var user = UUID()
        var choice = Choice()
        var finished: [String: Int] = [:]
        /// What each saved choice became, by its operation ID.
        var receipts: [String: (version: String, followsExpected: Bool)] = [:]
        var losesAnswer = false
        var refuses = false
        var turnsOffFirst = false
    }

    private static let state = Mutex(State())
    static var choice: Choice { state.withLock { $0.choice } }

    static func reset(couple: UUID, user: UUID) {
        state.withLock { $0 = State(couple: couple, user: user) }
    }

    static func losesNextAnswer() { state.withLock { $0.losesAnswer = true } }
    static func refusesNextChoice() { state.withLock { $0.refuses = true } }
    /// The other phone's Off arrives after this phone's reads and before its next write.
    static func turnsOffBeforeNextChoice() { state.withLock { $0.turnsOffFirst = true } }

    /// What `get_partner_location_visibility` pushes to each of the person's phones.
    static func screen() throws -> Data {
        let state = state.withLock { $0 }
        let choice = state.choice
        let sharing = choice.pausedUntil == nil ? "not_sharing" : "viewer_paused"
        return try JSONSerialization.data(withJSONObject: [
            "couple_id": state.couple.uuidString, "viewer_user_id": state.user.uuidString,
            "visibility_state": choice.isEnabled ? sharing : "disabled",
            "viewer_sharing_enabled": choice.isEnabled, "partner_sharing_enabled": false,
            "partner_location_is_stale": false, "viewer_paused_until": choice.pausedUntil as Any? ?? NSNull(),
            "viewer_choice_at": choice.version ?? "-", "updated_at": PaeoniaConvexClient.formatISO8601(.now),
        ])
    }

    private static func answer(_ path: String, _ args: Row) -> Any {
        state.withLock { state -> Any in
            if path == "location:update_location_sharing_preference" {
                if state.turnsOffFirst { save(["p_client_operation_id": "other"], in: &state) }
                state.turnsOffFirst = false
                save(args, in: &state)
            }
            let choice = state.choice
            let receipt = state.receipts[args["p_client_operation_id"] as? String ?? ""]
            let row: Row = [
                "couple_id": state.couple.uuidString, "user_id": state.user.uuidString, "is_enabled": choice.isEnabled,
                "paused_until": choice.pausedUntil as Any? ?? NSNull(), "choice_at": choice.version as Any? ?? NSNull(),
                "updated_at": PaeoniaConvexClient.formatISO8601(.now),
                "follows_expected_choice": receipt?.followsExpected == true && receipt?.version == choice.version,
            ]
            return path == "location:get_own_location_sharing" ? row : [row]
        }
    }

    private static func save(_ args: Row, in state: inout State) {
        let now = PaeoniaConvexClient.formatISO8601(.now)
        let phone = args["p_client_id"] as? String ?? ""
        let sequence = (args["p_client_sequence"] as? NSNumber)?.intValue ?? 0
        let isEnabled = args["p_is_enabled"] as? Bool ?? false
        let created = args["p_local_created_at"] as? String ?? ""
        let operation = args["p_client_operation_id"] as? String ?? ""
        let followsExpected = args["p_expected_choice_at"] as? String == state.choice.version
        guard state.receipts[operation] == nil else { return }
        if isEnabled {
            guard followsExpected,
                  created >= state.choice.version ?? "", sequence > state.finished[phone] ?? 0 else { return }
        }
        state.finished[phone] = max(sequence, state.finished[phone] ?? 0)
        let pause = (args["p_paused_until"] as? String).flatMap { $0 > now ? $0 : nil }
        var version = now
        if let previous = state.choice.version, previous >= now,
           let date = PaeoniaConvexClient.parseISO8601(previous) {
            version = PaeoniaConvexClient.formatISO8601(date + 0.001)
        }
        state.choice = Choice(isEnabled: isEnabled, pausedUntil: pause, version: version)
        state.receipts[operation] = (version, followsExpected)
    }

    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class

    override func startLoading() {
        guard let url = request.url,
              let body = try? JSONSerialization.jsonObject(with: request.bodyData) as? Row,
              let path = body["path"] as? String
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let isRefused = url.lastPathComponent == "mutation" && Self.state.withLock { state in
            defer { state.refuses = false }
            return state.refuses
        }
        if isRefused {
            // Not a lost connection, so the outbox goes on with the choices behind this one.
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let reply = try? JSONSerialization.data(withJSONObject: [
                "status": "success", "value": Self.answer(path, body["args"] as? Row ?? [:]),
              ])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let isLost = url.lastPathComponent == "mutation" && Self.state.withLock { state in
            defer { state.losesAnswer = false }
            return state.losesAnswer
        }
        if isLost {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
