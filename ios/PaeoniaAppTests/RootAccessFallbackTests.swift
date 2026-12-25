// The purge below also clears the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The partner joined a moment ago. The app asked the server itself and opened the couple, but the
/// live feed has not saved that yet, so what this phone saved is from before the pairing. Whatever
/// the phone does with that older state, only the server may end the couple.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct RootAccessFallbackTests {
    /// What the feed had saved on this phone when the partner joined.
    enum Before: CaseIterable {
        case neverPaired
        case endedWithSomeoneElse
        /// The two of them ended it and brought it back, which keeps the couple's id.
        case endedWithTheSamePartner
    }

    @Test(arguments: Before.allCases)
    func aFailedCheckRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: before)
        let words = try await phone.writeSomething()

        await phone.server.goOffline()
        for _ in 1...2 {
            await model.refreshAfterPairingChange()
            phone.followLetter(in: model)
            #expect(model.state == .paired)
            #expect(try await phone.has(words))
        }

        await phone.server.answer(phone.paired)
        await model.refreshAfterPairingChange()
        phone.followLetter(in: model)
        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }

    @Test(arguments: Before.allCases)
    func openingTheAppWithoutAConnectionRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let first = try await phone.joined(after: before)
        let words = try await phone.writeSomething()
        await phone.close(first)

        await phone.server.goOffline()
        let model = phone.launch()
        await model.start()
        phone.followLetter(in: model)
        #expect(model.state != .paired)
        #expect(try await phone.has(words))

        await phone.server.answer(phone.paired)
        await model.refreshAfterPairingChange()
        phone.followLetter(in: model)
        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }

    /// Changing the day they got together writes into the saved state, which is still the old one.
    @Test(arguments: Before.allCases)
    func aStartDateSetRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: before)
        let words = try await phone.writeSomething()

        let dates = RelationshipStartedOnDataService(
            accessSnapshotStore: phone.saved, pendingOperationStore: phone.queue
        )
        try await dates.setStartedOn(
            try PairingStartDate(rawValue: "2026-12-01"), ownerUserID: phone.owner, operation: phone.operation()
        )
        try await Task.sleep(for: .milliseconds(300))
        phone.followLetter(in: model)

        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }
}

/// How the couple really ends before the feed has saved that it began.
extension RootAccessFallbackTests {
    enum End: CaseIterable {
        /// This person left, blocked or reported their partner.
        case left
        /// The partner left, blocked, reported, or deleted their account.
        case partnerLeft
        case banned
        /// The phone was away until the server had forgotten the couple.
        case forgotten
    }

    enum Heard: CaseIterable {
        case fromTheServer, afterAFailedCheck, afterAnOfflineLaunch, afterAnOfflineLaunchAndANewOne, fromTheFeed
    }

    @Test(arguments: End.allCases, Heard.allCases)
    func aCoupleThatReallyEndedIsStillPurged(end: End, heard: Heard) async throws {
        for before in Before.allCases {
            let phone = try PairingPhone()
            defer { phone.cleanUp() }
            var model = try await phone.joined(after: before)
            let words = try await phone.writeSomething()
            let ended = phone.ended(end)
            // The feed writes only what differs from what the phone saved.
            if heard == .fromTheFeed, end == .forgotten, before == .neverPaired { continue }

            switch heard {
            case .fromTheServer: break
            case .fromTheFeed:
                try await phone.feedSaves(ended)
                #expect(await waitUntil { @MainActor in model.state != .paired })
            case .afterAFailedCheck:
                await phone.server.goOffline()
                await model.refreshAfterPairingChange()
            case .afterAnOfflineLaunch, .afterAnOfflineLaunchAndANewOne:
                await phone.close(model)
                await phone.server.goOffline()
                model = phone.launch()
                await model.start()
            }
            if heard != .fromTheFeed {
                await phone.server.answer(ended)
                if heard == .afterAnOfflineLaunchAndANewOne {
                    await phone.close(model)
                    model = phone.launch()
                    await model.start()
                } else {
                    await model.refreshAfterPairingChange()
                }
            }

            #expect(model.state != .paired, "\(before)")
            #expect(try await !phone.hasAny(words), "\(before)")
            await phone.close(model)
        }
    }

    /// The feed saved the end, and the app was closed before its purge. The phone has no
    /// connection when it opens again, and what it saved is the newest it ever heard.
    @Test func anEndSavedBeforeTheAppClosedIsPurgedWithoutAConnection() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let first = try await phone.joined(after: .neverPaired)
        try await phone.feedSaves(phone.paired)
        #expect(await waitUntil { @MainActor in phone.owners.unsavedCoupleID == nil })
        let words = try await phone.writeSomething()
        await phone.close(first)
        try await phone.save(phone.ended(.partnerLeft))

        await phone.server.goOffline()
        let model = phone.launch()
        await model.start()
        #expect(model.state == .relationshipEndedNotice)
        #expect(try await !phone.hasAny(words))
        await phone.close(model)
    }

    enum Departure: CaseIterable {
        case signOut, deleteAccount, switchAccount
    }

    @Test(arguments: Departure.allCases)
    func whoeverLeavesThePhoneRightAfterPairingLeavesNothing(departure: Departure) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: .endedWithSomeoneElse)
        let words = try await phone.writeSomething()
        await phone.server.goOffline()
        await model.refreshAfterPairingChange()

        switch departure {
        case .signOut: await model.signOut()
        case .deleteAccount: await model.deleteAccount(appleAuthorizationCode: nil)
        case .switchAccount:
            await model.apply(.limitedAuthenticated(.test(id: UUID().uuidString, profileStatus: .complete)))
        }
        #expect(try await !phone.hasAny(words))
        #expect(try phone.letters.letter(ownerUserID: phone.owner) == nil)
        #expect(phone.owners.unsavedCoupleID == nil)
        await phone.close(model)
    }
}

/// One phone across launches: the saved access state, queue, drafts and letter are the real ones, and
/// only the server's answers and the live socket are the test's.
@MainActor
private final class PairingPhone {
    struct Words {
        let message: UUID
        let photo: UUID
    }

    let owner = UUID()
    let couple = UUID()
    let server = AccessServer()
    let saved: SwiftDataAccessSyncSnapshotRepository
    let queue: SwiftDataPendingSyncOperationRepository
    let letters: WaitingLetterStore
    private let root = URL.temporaryDirectory.appending(path: "RootAccessFallback-\(UUID().uuidString)")
    private let widgets = WidgetCanvasTestEnvironment()
    private let fixture: LivePurgeFixture
    private let photos: FileDailyAnswerMediaDraftStore
    private var socket = RecordingLiveTransport()
    private let defaultsName = "RootAccessFallbackTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: defaultsName))
        letters = WaitingLetterStore(directoryURL: root.appending(path: "letters"))
        photos = FileDailyAnswerMediaDraftStore(directoryURL: root.appending(path: "daily"))
        fixture = try LivePurgeFixture(
            widgetCanvas: widgets.makeService(), memoryMediaURL: root.appending(path: "memory"),
            dailyDrafts: photos, waitingLetters: letters
        )
        let container = fixture.localStore.container
        saved = SwiftDataAccessSyncSnapshotRepository(container: container, profilePhotoCache: nil)
        queue = SwiftDataPendingSyncOperationRepository(container: container)
    }

    /// Read from disk each time, as after a launch.
    var owners: UserDefaultsRootDeviceOwnerStore { UserDefaultsRootDeviceOwnerStore(defaults: defaults) }

    func cleanUp() {
        defaults.removePersistentDomain(forName: defaultsName)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
    }

    func launch() -> RootViewModel {
        socket = RecordingLiveTransport()
        let feeds = LiveSyncCoordinator(
            feeds: [AccessLiveFeed(snapshotStore: saved)], live: LiveQueryService(transport: socket)
        )
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        return RootViewModel(
            syncService: PaeoniaSyncService(
                streams: [RecordingSyncStream(streamKey: .relationship)], stateStore: InMemorySyncStateRepository(),
                pendingOperationStore: queue, localPrivacyPurger: fixture.purger, liveSync: feeds
            ),
            authService: FlowAuthService(restoredSession: session),
            accessRouteService: RemoteAccessRouteService(gateway: server), accessSnapshotStore: saved,
            inviteStore: TestPairingInviteStore(), pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(), liveSync: feeds, deviceOwnerStore: owners
        )
    }

    func close(_ model: RootViewModel) async {
        model.stopObservingAccessChanges()
        await model.liveSync?.stop()
        await model.syncService.stop()
    }

    /// A running app whose feed saved `before`, and which then heard from the server that the
    /// partner joined. The feed has nothing to say about that yet.
    func joined(after before: RootAccessFallbackTests.Before) async throws -> RootViewModel {
        let earlier = switch before {
        case .neverPaired: access(nil)
        case .endedWithSomeoneElse: access(state(UUID(), .ended, .endedNoticeSeen, endedAt: 1_790_000_000))
        case .endedWithTheSamePartner: access(state(couple, .ended, .endedNoticeSeen, endedAt: 1_790_000_000))
        }
        // The server's first answer says they haven't paid, so the test sees when the feed's comes in.
        await server.answer(RemoteAccessSnapshot(
            userEntitlement: nil, coupleEntitlement: nil, relationshipState: earlier.relationshipState
        ))
        let model = launch()
        await model.start()
        try #require(model.state != .unpaired)
        try await feedSaves(earlier)
        try #require(await waitUntil { @MainActor in model.state == .unpaired })

        await server.answer(paired)
        await model.refreshAfterPairingChange()
        try #require(model.state == .paired)
        return model
    }

    /// Pushes `access` through the feed until the phone has saved it.
    func feedSaves(_ access: RemoteAccessSnapshot) async throws {
        try #require(await waitUntil {
            try? self.socket.send([access])
            let stored = try? await self.saved.load(ownerUserID: self.owner)
            return stored != nil && stored?.relationshipState == access.relationshipState
                && stored?.isBanned == access.isBanned
        })
    }

    /// Puts `access` in the phone's store while the app is closed.
    func save(_ access: RemoteAccessSnapshot) async throws {
        try await saved.save(AccessSyncSnapshot(
            ownerUserID: owner, userEntitlement: access.userEntitlement, coupleEntitlement: access.coupleEntitlement,
            relationshipState: access.relationshipState, isBanned: access.isBanned
        ))
    }

    /// Things for the partner that exist only here: a queued message, a photo answer that isn't
    /// sent, and the letter that waited for them.
    func writeSomething() async throws -> Words {
        let words = Words(message: UUID(), photo: UUID())
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: words.message, clientSequence: 1),
            operationKind: .sendThreadMessage, idempotencyScope: "thread", requestData: Data("Hello you".utf8),
            coupleID: couple
        ))
        try photos.writeStagedMedia(Data([1, 2, 3]), instanceID: words.photo)
        var letter = WaitingLetter(startedAt: .now)
        letter.unfinished.text = "the lighthouse"
        letter = letter.offered(to: couple, on: .now)
        try letters.update(ownerUserID: owner) { $0 = letter }
        return words
    }

    func has(_ words: Words) async throws -> Bool {
        let queued = try await isQueued(words)
        let letter = try letters.letter(ownerUserID: owner)
        return queued && photos.stagedMediaData(instanceID: words.photo) != nil && letter != nil
    }

    /// Settles the letter with what the root shows, as the app does on every change.
    func followLetter(in model: RootViewModel) {
        WaitingLetterModel(store: letters).follow(model.waitingLetterCircumstances(in: .active))
    }

    /// The letter goes by its own rules once the root shows that the couple ended.
    func hasAny(_ words: Words) async throws -> Bool {
        let queued = try await isQueued(words)
        return queued || photos.stagedMediaData(instanceID: words.photo) != nil
    }

    private func isQueued(_ words: Words) async throws -> Bool {
        try await queue.inFlightOperations(ownerUserID: owner, kind: .sendThreadMessage)
            .contains { $0.operation.clientID == words.message }
    }

    func operation() -> SyncClientOperation {
        SyncClientOperation(clientID: UUID(), clientSequence: 1)
    }

    /// One value, so that the feed can save exactly what is already on screen.
    private(set) lazy var paired = access(state(couple, .active, .active))

    func ended(_ end: RootAccessFallbackTests.End) -> RemoteAccessSnapshot {
        switch end {
        case .left: access(state(couple, .ended, .left, endedAt: 1_800_000_000))
        case .partnerLeft: access(state(couple, .ended, .endedNoticePending, endedAt: 1_800_000_000))
        case .banned:
            RemoteAccessSnapshot(
                userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil, accountStatus: .banned
            )
        case .forgotten: access(nil)
        }
    }

    private func access(_ state: RemoteRelationshipState?) -> RemoteAccessSnapshot {
        let entitled = AccessSyncSnapshot.testPaired(ownerUserID: owner, coupleID: couple)
        return RemoteAccessSnapshot(
            userEntitlement: entitled.userEntitlement,
            coupleEntitlement: state?.isActiveRelationship == true ? entitled.coupleEntitlement : nil,
            relationshipState: state
        )
    }

    private func state(
        _ couple: UUID, _ status: RemoteRelationshipStatus, _ member: RemoteRelationshipMemberStatus,
        endedAt: TimeInterval? = nil
    ) -> RemoteRelationshipState {
        RemoteRelationshipState(
            coupleID: couple, relationshipStatus: status, memberStatus: member, acceptedInvite: false,
            partnerUserID: partner, partnerAccountName: nil, partnerProfilePhotoAssetID: nil, startedOn: "2026-06-24",
            endedAt: endedAt.map(Date.init(timeIntervalSince1970:)), deleteAfter: nil, endedNoticeSeenAt: nil
        )
    }

    private let partner = UUID()
}

/// Answers `access:get_access_snapshot` as the server would, or fails as without a connection.
private actor AccessServer: AccessGateway {
    private var current: RemoteAccessSnapshot?

    func answer(_ access: RemoteAccessSnapshot) { current = access }
    func goOffline() { current = nil }

    // The protocol's calls go to a server, so they are async even where this fake answers at once.
    // swiftlint:disable async_without_await
    func loadAccessSnapshot() async throws -> RemoteAccessSnapshot {
        guard let current else { throw URLError(.notConnectedToInternet) }
        return current
    }

    func markRelationshipEndedNoticeSeen(coupleID _: UUID) async throws {}
    func markFirstDayFinished(coupleID _: UUID) async throws {}
    func markReunionCelebrationSeen(coupleID _: UUID) async throws {}
    // swiftlint:enable async_without_await
}
#endif
