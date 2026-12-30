import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// Messages whose files iOS sends while the app is paused or closed. The outbox, the chat handler, the encryption and
/// the notes on disk are real. `Carrier` stands in for iOS, and the servers are stubs.
@MainActor
struct BackgroundUploadTests {
    @Test func aTextSentAfterAFilmWaitsAndArrivesAfterIt() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()

        try await phone.push()

        #expect(phone.carrier.began.map(\.operation) == [film])
        #expect(await phone.gateway.arrived.isEmpty)
        let waiting = try #require(try await phone.queued(film))
        #expect(waiting.lastFailureKind == .uploading)
        #expect(!waiting.hasFailedAttempt)

        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push()

        #expect(await phone.gateway.arrived == [film, text])
        #expect(phone.carrier.began.count == 1)
        #expect(phone.server.requestLabels == [
            "mutation media:create_pending_media_upload", "mutation media:finalize_media_upload"
        ])
    }

    /// People send several films and leave. iOS has all of them then, and the partner still gets everything in the
    /// order it was sent, whichever file is there first.
    @Test func severalFilmsStartTogetherAndArriveInOrder() async throws {
        let phone = try Phone()
        let films = try await (phone.sendVoice(), phone.sendVoice())
        let text = try await phone.sendText()
        let photos = try await phone.sendPhotos(2)

        try await phone.push()
        #expect(phone.carrier.began.map(\.operation) == [films.0, films.1, photos, photos])

        phone.carrier.finish(photos, .stored("kg2storage-id"))
        try await phone.push()
        phone.carrier.finish(films.1, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived.isEmpty)

        phone.carrier.finish(films.0, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [films.0, films.1, text, photos])
        #expect(phone.carrier.began.count == 4)
    }

    /// A check of the keys or iOS can interrupt a send right after its file has started. The file goes on, and its
    /// message still doesn't pass an earlier one.
    @Test func aPhotoWhoseSendWasInterruptedStillWaitsForTheFilm() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let photo = try await phone.sendPhotos(1)
        try await phone.push()
        try await phone.interrupt(photo)
        phone.carrier.finish(photo, .stored("kg2storage-id"))

        try await phone.push(.manualRefresh)
        #expect(await phone.gateway.arrived.isEmpty)

        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push(.manualRefresh)
        #expect(await phone.gateway.arrived == [film, photo])
    }

    /// A check of the keys, a slow line or iOS can stop a send halfway. What the person sent after it still waits.
    @Test(arguments: Stop.allCases)
    fileprivate func aTextNeverPassesAFilmWhoseSendWasStopped(_ stop: Stop) async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()
        try await phone.push()
        switch stop {
        case .closedWhileSending:
            try await phone.outbox.markSending(clientOperationID: film, at: Date())
            try await phone.outbox.resetInFlight(ownerUserID: phone.server.ownerUserID)
        case .interrupted:
            try await phone.interrupt(film)
        case .timedOut:
            phone.carrier.finish(film, .stored("kg2storage-id"))
            try await phone.fail(film, URLError(.timedOut), retryAt: .distantFuture)
        case .timedOutAfterLostConnections:
            phone.carrier.finish(film, .stored("kg2storage-id"))
            for _ in 1...3 { try await phone.fail(film, URLError(.networkConnectionLost), retryAt: Date()) }
            try await phone.fail(film, URLError(.timedOut), retryAt: .distantFuture)
        case .offline:
            phone.carrier.finish(film, .stored("kg2storage-id"))
            try await phone.fail(film, URLError(.notConnectedToInternet), retryAt: .distantFuture)
        }

        try await phone.push()
        #expect(await phone.gateway.arrived.isEmpty)

        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push(.manualRefresh)
        #expect(await phone.gateway.arrived == [film, text])
        #expect(phone.carrier.began.count == 1)
    }

    /// The server may never take it, and then nothing else in the chat would go either.
    @Test func aFilmTheServerKeepsRefusingLetsTheNextMessageGo() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()
        for attempt in 1...3 {
            #expect(await phone.gateway.arrived.isEmpty, "try \(attempt)")
            try await phone.fail(film, URLError(.badServerResponse), retryAt: .distantFuture)
            try await phone.push()
        }
        #expect(await phone.gateway.arrived == [text])
    }

    /// The first film may take an hour, and the app can be closed when it is there.
    @Test func aMessageThatWasInterruptedStartsTheRestOfItsFilesAtOnce() async throws {
        let phone = try Phone()
        let photos = try await phone.sendPhotos(3)
        let text = try await phone.sendText()
        let queue = Task { try await phone.push() }
        phone.carrier.whenBegun = { queue.cancel() }
        await #expect(throws: CancellationError.self) { try await queue.value }
        phone.carrier.whenBegun = nil
        #expect(phone.carrier.began.count == 1)

        try await phone.push()
        #expect(Set(phone.carrier.began.map(\.asset)).count == 3)
        #expect(phone.carrier.began.count == 3)

        phone.carrier.finish(photos, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [photos, text])
    }

    /// Films that share a slow connection can all run out of time, where each alone would arrive.
    @Test func filmsThatRanOutOfTimeTogetherGoOneByOne() async throws {
        let phone = try Phone()
        let films = try await (phone.sendVoice(), phone.sendVoice())
        try await phone.push()
        phone.clock.advance(by: 900)
        phone.carrier.finish(films.0, .refused(status: 408, body: ""))
        phone.carrier.finish(films.1, .refused(status: 408, body: ""))
        try await phone.push(.manualRefresh)

        try await phone.push(.manualRefresh)
        #expect(phone.carrier.began.map(\.operation) == [films.0, films.1, films.0])
        phone.carrier.finish(films.0, .stored("kg2storage-id"))
        try await phone.push()
        phone.carrier.finish(films.1, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [films.0, films.1])
    }

    /// iOS closed the app during the upload and starts it again when the file is there.
    @Test func aNewLaunchSendsTheMessageWithoutTheFile() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()

        let next = try phone.relaunched(arrived: .stored("kg2storage-id"))
        try await next.push()
        try await next.push()

        #expect(await next.gateway.arrived == [film])
        #expect(next.carrier.began.isEmpty)
    }

    /// The person swiped the app away in the moment between the file's arrival and the note about it. The phone can't
    /// know that the server has the file, so the same sealed file goes again, for the same one message.
    @Test func aFileWhoseArrivalWasNeverSavedGoesAgainForTheSameMessage() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        let first = try #require(phone.carrier.began.first)
        let reservation = phone.server.reserveArgs["p_client_operation_id"] as? String

        phone.clock.advance(by: 40)
        let next = try phone.relaunched(arrived: nil)
        try await next.push()

        let second = try #require(next.carrier.began.first)
        #expect(second.sha256 == first.sha256)
        #expect(second.asset == first.asset)
        #expect(next.server.reserveArgs["p_client_operation_id"] as? String == reservation)
        #expect(await next.gateway.arrived.isEmpty)

        next.carrier.finish(film, .stored("kg2storage-id"))
        try await next.push()
        try await next.push()
        #expect(await next.gateway.arrived == [film])
    }

    /// iOS can be slow to tell a new launch about a file, after the phone has given it up for lost.
    @Test func aFileThatIOSTellsAboutLateIsNotSentAgain() async throws {
        let phone = try Phone()
        let photos = try await phone.sendPhotos(2)
        try await phone.push()
        phone.clock.advance(by: 40)

        let next = try phone.relaunched(arrived: nil)
        await next.transfers.restore()
        for ticket in phone.carrier.began { next.carrier.finish(ticket, .stored("kg2storage-id")) }
        try await next.push()

        #expect(await next.gateway.arrived == [photos])
        #expect(next.carrier.began.isEmpty)
    }

    /// A reply from a notification runs a queue of its own beside the app's.
    @Test func twoQueuesStartAFileOnlyOnce() throws {
        let phone = try Phone()
        let (file, reservation) = try phone.file(of: 1_000)
        let message = UUID()
        for _ in 1...2 {
            let errand = UploadTransfers.Errand(phone.transfers, owner: phone.server.ownerUserID, operation: message)
            #expect(try errand.begin(file, reservation: reservation))
        }
        #expect(phone.carrier.began.count == 1)

        phone.carrier.finish(message, .stored("kg2storage-id"))
        let late = UploadTransfers.Errand(phone.transfers, owner: phone.server.ownerUserID, operation: message)
        #expect(try !late.begin(file, reservation: reservation))
        #expect(phone.carrier.began.count == 1)
        guard case .stored = late.standing(of: file) else {
            Issue.record("the file is no longer there")
            return
        }
    }

    /// The run that asks for an address is the only one left to finish the message.
    @Test func aFileThatArrivesWhileItsAddressIsOnTheWayIsTakenIn() async throws {
        let phone = try Phone()
        _ = try await UploadErrands.$current.withValue(OvertakenErrand()) { try await phone.upload() }
        #expect(phone.server.requestLabels == [
            "mutation media:create_pending_media_upload", "mutation media:finalize_media_upload"
        ])
    }

    /// iOS waits ever longer after each break. The phone may lose its connection and be locked right after, so iOS
    /// has the file all the time, and the new try waits for no answer from the server.
    @Test func aFileThatStandsStillStartsOverWithoutAGap() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()
        try await phone.push()
        phone.server.failsReservations = true

        for _ in 1...2 { phone.carrier.standStill(try #require(phone.carrier.began.last), sent: 1_000) }
        try await phone.push()

        #expect(phone.transfers.isUnderway(film))
        #expect(Set(phone.carrier.began.map(\.attempt)).count == 3)
        #expect(Set(phone.carrier.began.map(\.asset)).count == 1)
        #expect(Set(phone.carrier.addresses).count == 1)
        #expect(phone.server.requestLabels == ["mutation media:create_pending_media_upload"])

        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [film, text])
    }

    /// The server can be done with the old transfer just as the new one starts, and then it gets the file twice.
    @Test func theFirstOfTwoTransfersToArriveIsTheOneThatCounts() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        phone.carrier.standStill(
            try #require(phone.carrier.began.last), sent: 1_000, then: .stored("kg2first-id")
        )
        try await phone.push()
        #expect(await phone.gateway.arrived == [film])

        phone.carrier.finish(film, .stored("kg2second-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [film])
        #expect(phone.server.finalizeArgs["p_storage_id"] as? String == "kg2first-id")
        #expect(phone.server.requestLabels == [
            "mutation media:create_pending_media_upload", "mutation media:finalize_media_upload",
        ])
    }

    /// The new transfer can be refused before the old one tells that it got there.
    @Test func aFileThatArrivedCountsAlsoAfterARefusal() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        let first = try #require(phone.carrier.began.last)
        phone.carrier.standStill(first, sent: 1_000, then: nil)
        phone.carrier.finish(film, .refused(status: 503, body: ""))
        phone.carrier.finish(first, .stored("kg2first-id"))
        try await phone.push()

        #expect(await phone.gateway.arrived == [film])
        #expect(phone.server.finalizeArgs["p_storage_id"] as? String == "kg2first-id")
        #expect(phone.carrier.began.count == 2)
    }

    /// A full phone can't save the note about a new transfer, so iOS keeps the old one.
    @Test func aFileStaysWithIOSWhenANewStartCantBeSaved() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        let folder = try #require(phone.carrier.files.last).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        phone.carrier.standStill(try #require(phone.carrier.began.last), sent: 1_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(phone.transfers.isUnderway(film))

        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [film])
        #expect(phone.carrier.began.count == 1)
    }

    /// The address is an hour old at the most, and a new transfer doesn't make it younger.
    @Test func anAddressThatRanOutIsNobodysFailedTry() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        phone.clock.advance(by: 55 * 60)
        phone.carrier.standStill(try #require(phone.carrier.began.last), sent: 0)
        phone.clock.advance(by: 5)
        phone.carrier.finish(film, .refused(status: 401, body: ""))
        try await phone.push()

        #expect(try await phone.queued(film)?.timedOutAttempts == 0)
        #expect(try await phone.queued(film)?.lastFailureKind == .uploading)
        #expect(phone.carrier.began.count == 3)
    }

    @Test func startingOverStopsAtTheDataLimit() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        for _ in 1...10 where phone.transfers.isUnderway(film) {
            phone.carrier.standStill(try #require(phone.carrier.began.last), sent: 20_000_000)
        }
        #expect(phone.carrier.began.count == 4)
        try await phone.push()
        #expect(await phone.shownDeliveries() == [.failed])
    }

    /// The server counts the hour from the first reservation, also when the file started again later.
    @Test func aFileThatArrivedAfterItsReservationRanOutIsStillTakenIn() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        phone.carrier.finish(film, .stored("kg2storage-id"))
        phone.server.refuseNextFinalization(code: "22023", message: "media upload reservation is expired")

        try await phone.push()

        #expect(await phone.gateway.arrived == [film])
        #expect(phone.carrier.began.count == 1)
        #expect(phone.server.requestLabels.map { $0.replacing("mutation media:", with: "") } == [
            "create_pending_media_upload", "finalize_media_upload",
            "create_pending_media_upload", "finalize_media_upload"
        ])
    }

    /// iOS woke the app because a film arrived, and may not do so again for a long time.
    @Test func aCallThatFailsInAWokenAppGoesAgainBeforeIOSPausesIt() async throws {
        let phone = try Phone(retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 30))
        let film = try await phone.sendVoice()
        try await phone.push()
        phone.carrier.finish(film, .stored("kg2storage-id"))
        await phone.gateway.setSendError(URLError(.networkConnectionLost))
        let service = phone.service()

        async let connection: Void = {
            try await Task.sleep(for: .seconds(1))
            await phone.gateway.setSendError(nil)
        }()
        await service.sendWhileClosed(as: phone.session, within: .seconds(20))
        try await connection

        #expect(await phone.gateway.arrived == [film])
    }

    @Test func everyFileOfAMessageStartsBeforeTheAppCanClose() async throws {
        let phone = try Phone()
        let message = try await phone.sendPhotos(5)

        try await phone.push()

        #expect(phone.carrier.began.map(\.operation) == Array(repeating: message, count: 5))
        phone.carrier.finish(message, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [message])
        #expect(phone.carrier.began.count == 5)
    }

    @Test func takingAMessageBackStopsItsFile() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let service = phone.service()
        await service.configure(session: phone.session)
        _ = await service.runOnce(reason: .localChange)

        #expect(try await phone.outbox.discardUnsent(clientOperationID: film))
        await service.stopTransfersWithoutWrite()

        #expect(phone.carrier.cancelled == [film])
        phone.carrier.finish(film, .stored("kg2storage-id"))
        _ = await service.runOnce(reason: .localChange)
        #expect(await phone.gateway.arrived.isEmpty)
        await service.stop()
    }

    /// Signing out, leaving and deleting the account all remove the sealed files.
    @Test func aPurgeStopsEveryFileBeforeItDeletesThem() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        let errand = UploadTransfers.Errand(phone.transfers, owner: phone.server.ownerUserID, operation: film)
        let file = try #require(phone.carrier.files.first)

        let media = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let app = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: media,
            mediaUploads: OutgoingFiles(store: phone.store, transfers: phone.transfers)
        )
        #expect(await app.purger.purge(ownerUserID: phone.server.ownerUserID, scope: .departingUser) == .completed)

        #expect(phone.carrier.cancelled == [film])
        #expect(!phone.transfers.isUnderway(film))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        // A send that was between the reservation and its file when the purge came starts nothing.
        await #expect(throws: CancellationError.self) {
            try await UploadErrands.$current.withValue(errand) { try await phone.upload() }
        }
        #expect(phone.carrier.began.count == 1)
    }

    /// Deleting everything else can take seconds, and iOS would go on sending meanwhile.
    @Test func aPurgeStopsTheFilesFirstAndNeverWaitsLongForIt() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        try await phone.push()
        phone.carrier.cancelDelay = .seconds(20)
        let drafts = DraftsThatWatch(phone.carrier)
        let media = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let app = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: media, dailyDrafts: drafts,
            mediaUploads: OutgoingFiles(store: phone.store, transfers: phone.transfers)
        )

        let started = ContinuousClock.now
        #expect(await app.purger.purge(ownerUserID: phone.server.ownerUserID, scope: .departingUser) == .completed)

        #expect(drafts.cancelledBefore == [film])
        #expect(started.duration(to: .now) < .seconds(15))
    }

    /// The server ends an upload that takes longer than it allows. Sending the same film over and over would only use
    /// up mobile data, so the third time it shows as not sent, and what waited behind it goes.
    @Test func aFilmTheServerCutsOffThreeTimesStopsAndLetsTheNextMessageGo() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()
        for round in 1...3 {
            #expect(await phone.gateway.arrived.isEmpty, "round \(round)")
            try await phone.push(.manualRefresh)
            phone.clock.advance(by: 300)
            phone.carrier.finish(film, .refused(status: 408, body: ""))
            try await phone.push()
        }

        #expect(phone.carrier.began.count == 3)
        #expect(try await phone.queued(film) == nil)
        #expect(await phone.gateway.arrived == [text])
    }

    /// Its file never got there, so the partner can't have opened it.
    @Test func aViewOncePhotoThatNeverArrivedShowsAsNotSent() async throws {
        let phone = try Phone()
        let photo = try await phone.sendPhotos(1, viewOnce: true)
        try await phone.cutOffThreeTimes(photo)

        #expect(try await phone.queued(photo) == nil)
        #expect(await phone.shownDeliveries() == [.failed])
    }

    /// The first message makes the chat, so the ones behind it have nowhere to go without it.
    @Test func aFirstMessageThatGivesUpDoesNotLeaveTheNextOnesWaiting() async throws {
        let phone = try Phone()
        let film = try await phone.startChat()
        let text = try await phone.sendText(inNewChat: true)
        try await phone.cutOffThreeTimes(film)

        #expect(try await phone.queued(text) == nil)
        #expect(await phone.shownDeliveries() == [.failed, .failed])
        #expect(await phone.gateway.arrived.isEmpty)
    }

    /// A connection that keeps breaking off makes iOS send the file over and over. That stops at a limit, so one film
    /// can't use up the mobile data. What the person tries again starts a new count.
    @Test func aFilmThatKeepsBreakingOffStopsAtItsDataLimit() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let text = try await phone.sendText()
        for round in 1...3 {
            #expect(await phone.gateway.arrived.isEmpty, "round \(round)")
            try await phone.push(.manualRefresh)
            phone.clock.advance(by: 600)
            phone.carrier.finish(film, .lost(URLError.Code.networkConnectionLost.rawValue), sent: 20_000_000)
            try await phone.push(.manualRefresh)
        }

        #expect(phone.carrier.began.count == 3)
        #expect(try await phone.queued(film) == nil)
        #expect(await phone.gateway.arrived == [text])
    }

    /// A photo that breaks off in every tunnel still goes. A three-minute film may start three times.
    @Test(arguments: [(size: 1_500_000, tries: 34), (size: 59_000_000, tries: 3)])
    func theDataLimitLeavesRoomForABadConnection(size: Int, tries: Int) throws {
        let phone = try Phone()
        let (file, reservation) = try phone.file(of: size)
        let errand = UploadTransfers.Errand(phone.transfers, owner: phone.server.ownerUserID, operation: UUID())

        for attempt in 1...tries {
            _ = try errand.begin(file, reservation: reservation)
            phone.clock.advance(by: 600)
            let brokeOff = UploadOutcome.lost(URLError.Code.networkConnectionLost.rawValue)
            phone.carrier.finish(errand.operation, brokeOff, sent: Int64(size))
            guard case let .failed(error) = errand.standing(of: file) else {
                Issue.record("try \(attempt) is not over")
                return
            }
            #expect((error as? UploadCutShort)?.isLast == (attempt == tries ? true : nil), "try \(attempt)")
        }
    }

    /// No connection is never a failed try, however long it lasts and however often iOS gives up on it.
    @Test func timeWithoutAConnectionNeverEndsAMessage() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        for _ in 1...5 {
            try await phone.push(.manualRefresh)
            phone.clock.advance(by: 24 * 60 * 60)
            phone.carrier.finish(film, .lost(URLError.Code.notConnectedToInternet.rawValue))
            try await phone.push(.manualRefresh)
        }
        // The address ran out while the file waited.
        try await phone.push(.manualRefresh)
        phone.clock.advance(by: 2 * 60 * 60)
        phone.carrier.finish(film, .refused(status: 401, body: ""))
        try await phone.push()

        let waiting = try #require(try await phone.queued(film))
        #expect(waiting.timedOutAttempts == 0)
        #expect(phone.transfers.isUnderway(film))
        phone.carrier.finish(film, .stored("kg2storage-id"))
        try await phone.push()
        #expect(await phone.gateway.arrived == [film])
    }

    /// A film that gave up stays on the phone until the person decides about it. The next ones still start together.
    @Test func aFilmThatGaveUpLeavesRoomForTheNextOnes() throws {
        let phone = try Phone()
        let (film, reservation) = try phone.file(of: 60_000_000)
        let errand = UploadTransfers.Errand(phone.transfers, owner: phone.server.ownerUserID, operation: UUID())
        _ = try errand.begin(film, reservation: reservation)
        #expect(!phone.transfers.hasRoom(owner: errand.owner))

        phone.carrier.finish(errand.operation, .lost(URLError.Code.networkConnectionLost.rawValue), sent: 180_000_000)
        guard case .failed = errand.standing(of: film) else {
            Issue.record("the film did not give up")
            return
        }
        #expect(phone.transfers.hasRoom(owner: errand.owner))
    }

    @Test func filesOfSentMessagesLeaveRoomForMore() async throws {
        let phone = try Phone()
        let photos = try await phone.sendPhotos(50)
        try await phone.push()
        #expect(!phone.transfers.hasRoom(owner: phone.server.ownerUserID))
        phone.carrier.finish(photos, .stored("kg2storage-id"))
        #expect(!phone.transfers.hasRoom(owner: phone.server.ownerUserID))

        try await phone.push()
        #expect(await phone.gateway.arrived == [photos])
        #expect(phone.transfers.hasRoom(owner: phone.server.ownerUserID))
    }

    /// What ends the wait starts the next run. A retry date that has passed would start one empty run after another
    /// for as long as the upload takes.
    @Test(arguments: Wait.allCases)
    fileprivate func aMessageThatWaitsStartsNoEmptyRuns(_ wait: Wait) async throws {
        let phone = try Phone(
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 30), isOffline: wait == .behindAnOfflineFilm
        )
        let runs = RecordingSyncStream(streamKey: .memories)
        let service = phone.service(besides: runs)
        await service.configure(session: phone.session)
        let earlier = try await wait == .behindItsOwnPhoto ? phone.sendPhotos(2) : phone.sendVoice()
        if wait != .behindItsOwnPhoto {
            let text = try await phone.sendText()
            switch wait {
            case .neverTried: break
            case .closedWhileSending:
                try await phone.outbox.markSending(clientOperationID: text, at: Date())
                try await phone.outbox.resetInFlight(ownerUserID: phone.server.ownerUserID)
            default: try await phone.fail(text, URLError(.badServerResponse), retryAt: Date())
            }
        }
        await service.start()
        try await Task.sleep(for: .milliseconds(500))
        if wait == .behindItsOwnPhoto {
            phone.carrier.finish(try #require(phone.carrier.began.first), .refused(status: 500, body: ""))
            try await Task.sleep(for: .milliseconds(500))
            try await phone.outbox.endRetryDelay(clientOperationID: earlier)
            await service.scheduleSync(reason: .localChange)
            try await Task.sleep(for: .milliseconds(500))
        }

        let before = await runs.events.count
        try await Task.sleep(for: .seconds(1))
        let after = await runs.events.count
        #expect(before > 0)
        #expect(after == before)
        #expect(await phone.gateway.arrived.isEmpty)
        #expect(phone.transfers.isUnderway(earlier) == (wait != .behindAnOfflineFilm))
        await service.stop()
    }

    /// Sign-out waits a few seconds for what can still go.
    @Test func signingOutWaitsForAFileThatIsAlmostThere() async throws {
        let phone = try Phone()
        let film = try await phone.sendVoice()
        let service = phone.service()
        await service.configure(session: phone.session)
        phone.carrier.answersAtOnce = true

        await service.flushPendingWrites(timeout: .seconds(20))

        #expect(await phone.gateway.arrived == [film])
        await service.stop()
    }
}

/// Remembers which files had been stopped when the purge came to the drafts.
private nonisolated final class DraftsThatWatch: DailyAnswerMediaDraftStoring {
    private let carrier: Carrier
    private let seen = Mutex<Set<UUID>?>(nil)
    var cancelledBefore: Set<UUID>? { seen.withLock(\.self) }

    init(_ carrier: Carrier) { self.carrier = carrier }

    func writeStagedMedia(_: Data, instanceID _: UUID) {}
    func stagedMediaData(instanceID _: UUID) -> Data? { nil }
    func removeStagedMedia(instanceID _: UUID) {}
    func clearAll() { seen.withLock { $0 = $0 ?? carrier.cancelled } }
}

/// Another queue's transfer of the same file gets there while this one asks for an address.
private nonisolated final class OvertakenErrand: UploadErrand {
    private let reservation = Mutex<MediaUploadReservation?>(nil)

    func standing(of _: EncryptedMediaUploadStore.Prepared) -> UploadStanding {
        reservation.withLock { $0.map { .stored(id: "kg2storage-id", reservation: $0) } ?? .none }
    }

    func begin(_: EncryptedMediaUploadStore.Prepared, reservation: MediaUploadReservation) -> Bool {
        self.reservation.withLock { $0 = reservation }
        return false
    }

    func finalized(_: EncryptedMediaUploadStore.Prepared) {}
    func forget(_: EncryptedMediaUploadStore.Prepared) {}
    func hasArrived(_: UUID) -> Bool { true }
    func hasRoom(afterCut _: Bool, besides _: Int) -> Bool { true }
}

struct UploadPaceTests {
    private let start = Date()
    private let film = UUID()

    /// Asks every ten seconds from `from` to `to`, and tells when the film should start over.
    private func firstStandstill(
        _ pace: inout UploadPace, sent: Int64, from: Int, to: Int, isOffline: Bool = false,
        besides others: (Int) -> [UUID: UploadPace.Transfer] = { _ in [:] }
    ) -> Int? {
        stride(from: from, through: to, by: 10).first { second in
            let transfers = others(second).merging([film: .init(sent: sent, size: 1_000)]) { $1 }
            return pace.standstills(
                in: transfers, isOffline: isOffline, at: start.addingTimeInterval(TimeInterval(second))
            ).contains(film)
        }
    }

    @Test func aTransferStandsStillAfterAMinuteWithoutAByte() {
        var pace = UploadPace()
        #expect(firstStandstill(&pace, sent: 0, from: 0, to: 50) == nil)
        #expect(firstStandstill(&pace, sent: 400, from: 60, to: 300) == 120)
    }

    /// A slow connection still has to take the last bytes.
    @Test func aFileThatOnlyWaitsForItsAnswerGetsLonger() {
        var pace = UploadPace()
        #expect(firstStandstill(&pace, sent: 1_000, from: 0, to: 600) == 300)
    }

    /// Without this, a file on a connection that is only slow would start over for ever.
    @Test func eachNewStartWaitsLonger() {
        var pace = UploadPace()
        #expect(firstStandstill(&pace, sent: 0, from: 0, to: 600) == 60)
        #expect(firstStandstill(&pace, sent: 1, from: 70, to: 600) == 190)
        #expect(firstStandstill(&pace, sent: 0, from: 200, to: 600) == 440)
        // A file that gets there shows that the connection works again.
        pace.fileArrived()
        #expect(firstStandstill(&pace, sent: 1, from: 450, to: 900) == 510)
    }

    /// Ten photos behind a film wait for their turn with iOS.
    @Test func aFileThatWaitsForItsTurnDoesNotStandStill() {
        var pace = UploadPace()
        let other = UUID()
        #expect(firstStandstill(&pace, sent: 0, from: 0, to: 900) {
            [other: .init(sent: Int64($0 / 30), size: 90_000)]
        } == nil)
    }

    /// iOS may have sent it all along.
    @Test func timeAwayFromTheAppDoesNotCount() {
        var pace = UploadPace()
        #expect(firstStandstill(&pace, sent: 400, from: 0, to: 20) == nil)
        #expect(firstStandstill(&pace, sent: 400, from: 600, to: 900) == 660)
    }

    @Test func timeWithoutAConnectionDoesNotCount() {
        var pace = UploadPace()
        #expect(firstStandstill(&pace, sent: 400, from: 0, to: 600, isOffline: true) == nil)
        #expect(firstStandstill(&pace, sent: 400, from: 610, to: 900) == 660)
    }
}

private enum Stop: CaseIterable {
    case closedWhileSending, interrupted, timedOut, timedOutAfterLostConnections, offline
}

private enum Wait: CaseIterable {
    case neverTried, failedBefore, closedWhileSending, behindAnOfflineFilm, behindItsOwnPhoto
}

/// One phone with its outbox and what lies on its disk.
@MainActor
private struct Phone {
    let server: MediaUploadStub
    let gateway: ChatTestGateway
    let outbox: SwiftDataPendingSyncOperationRepository
    let clock: UploadClock
    let carrier: Carrier
    let transfers: UploadTransfers
    let store: EncryptedMediaUploadStore
    let session: SyncSession
    private let chat = InMemoryThreadChatCache()
    private let local: PaeoniaLocalStore
    private let directory: URL
    private let drain: PendingSyncOperationDrainStream
    private let uploads: LiveDailyAnswerMediaUploadService
    private let clientID = UUID()

    init(
        retryPolicy: PendingSyncOperationRetryPolicy = .init(baseDelaySeconds: 0), isOffline: Bool = false
    ) throws {
        try self.init(
            server: MediaUploadStub(), gateway: ChatTestGateway(threadID: UUID(), messageID: UUID()),
            local: PaeoniaLocalStore(inMemory: true), clock: UploadClock(), carrier: Carrier(),
            directory: URL.temporaryDirectory.appending(path: UUID().uuidString), retryPolicy: retryPolicy,
            isOffline: isOffline
        )
    }

    private init(
        server: MediaUploadStub, gateway: ChatTestGateway, local: PaeoniaLocalStore, clock: UploadClock,
        carrier: Carrier, directory: URL, retryPolicy: PendingSyncOperationRetryPolicy = .init(baseDelaySeconds: 0),
        isOffline: Bool = false
    ) throws {
        self.server = server
        self.gateway = gateway
        self.local = local
        self.clock = clock
        self.carrier = carrier
        self.directory = directory
        outbox = SwiftDataPendingSyncOperationRepository(container: local.container)
        session = SyncSession(userID: server.ownerUserID, activeCoupleID: server.coupleID)
        transfers = UploadTransfers(directory: directory, carrier: carrier) { clock.now }
        store = EncryptedMediaUploadStore(directory: directory)
        uploads = LiveDailyAnswerMediaUploadService(
            client: try server.makeClient(), reservedParentKind: "thread_message_media", store: store
        )
        let alice = server.alice
        drain = PendingSyncOperationDrainStream(
            handlers: [
                CreateChatThreadOperationHandler(gateway: gateway, cache: chat, mediaUploadService: uploads),
                SendChatMessageOperationHandler(gateway: gateway, cache: chat, mediaUploadService: uploads)
            ],
            access: PendingSyncAccess { try alice.requireOnlineIdentity() },
            transfers: transfers,
            retryPolicy: retryPolicy,
            isOffline: { isOffline },
            reloadWidgets: { _ in }
        )
    }

    /// The app starts again. `outcome` is what iOS tells about the files that were on their way.
    func relaunched(arrived outcome: UploadOutcome?) throws -> Phone {
        try Phone(
            server: server, gateway: gateway, local: local, clock: clock,
            carrier: Carrier(closedWith: carrier.began, outcome), directory: directory
        )
    }

    func push(_ reason: SyncRequestReason = .localChange) async throws {
        try await drain.push(context: SyncContext(
            session: session, reason: reason, pendingOperationStore: outbox, encryption: server.alice
        ))
    }

    func service(besides others: any SyncStream...) -> PaeoniaSyncService {
        PaeoniaSyncService(
            streams: [drain] + others, stateStore: InMemorySyncStateRepository(), pendingOperationStore: outbox,
            localPrivacyPurger: NoOpLocalPrivacyPurger(), networkPaths: { AsyncStream { _ in } }, transfers: transfers
        )
    }

    func queued(_ id: UUID) async throws -> PendingSyncOperationSnapshot? {
        try await outbox.unfinished(ownerUserID: server.ownerUserID, kind: .sendThreadMessage)
            .first { $0.operation.id == id }
    }

    func shownDeliveries() async -> [ThreadChatDelivery] {
        await chat.messages(ownerUserID: server.ownerUserID, subjectID: ThreadChatSubject.couple.id).map(\.delivery)
    }

    /// The server ends the upload before the whole file is there, until the message gives up.
    func cutOffThreeTimes(_ id: UUID) async throws {
        for _ in 1...3 {
            try await push(.manualRefresh)
            clock.advance(by: 300)
            carrier.finish(id, .refused(status: 408, body: ""))
            try await push()
        }
    }

    /// Leaves the write as a send that failed does.
    func fail(_ id: UUID, _ error: any Error, retryAt date: Date) async throws {
        try await outbox.markSending(clientOperationID: id, at: Date())
        try await outbox.markRetryableFailure(
            clientOperationID: id, failure: PendingSyncFailure(error), nextRetryAt: date, at: Date()
        )
    }

    /// Leaves the write as a send that was cancelled halfway does.
    func interrupt(_ id: UUID) async throws {
        let write = try #require(try await queued(id))
        try await outbox.markSending(clientOperationID: id, at: Date())
        try await outbox.waitForAccess(
            write, afterSending: true, policy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )
    }

    func sendText(inNewChat: Bool = false) async throws -> UUID {
        try await send(body: "After the film", inNewChat: inNewChat)
    }

    func sendVoice() async throws -> UUID {
        try await send(voice: voice())
    }

    /// The first message of a chat, with a recording.
    func startChat() async throws -> UUID {
        try await enqueue(.createChatThreadWithMessage, CreateChatThreadPayload(
            subject: .couple, coupleID: server.coupleID, body: "", voice: voice()
        ))
    }

    func sendPhotos(_ count: Int, viewOnce: Bool = false) async throws -> UUID {
        let photo = try EncryptedMediaTests.photo()
        return try await send(attachments: ThreadChatAttachmentsPayload(
            messageID: UUID(),
            items: (0..<count).map { _ in
                .init(
                    kind: .photo, local: .bytes(photo), width: 20, height: 10,
                    reserveOperation: operation(), finalizeOperation: operation()
                )
            }
        ), viewOnce: viewOnce)
    }

    /// A sealed file that says it has this size, without its bytes.
    func file(of size: Int) throws -> (EncryptedMediaUploadStore.Prepared, MediaUploadReservation) {
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: server.ownerUserID, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "thread_message", mediaType: "video"
        )
        let folder = EncryptedMediaUploadStore.folder(in: directory, owner: item.ownerUserID, id: item.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reference = EncryptedMediaReference(
            item: item, byteSize: size, sha256: "sealed", encryptedDescriptor: "sealed"
        )
        let reservation = MediaUploadReservation(
            mediaAssetID: item.id, bucket: "", storagePath: "", uploadURL: URL(string: "https://paeonia.test/upload")
        )
        return (.init(reference: reference, url: folder.appending(path: "ciphertext")), reservation)
    }

    func upload() async throws -> UUID {
        try await PaeoniaEncryption.$pendingIdentity.withValue(server.alice.requireOnlineIdentity()) {
            try await uploads.uploadMedia(
                DailyAnswerUploadMedia(
                    data: MediaUploadStub.recording, purpose: .voice, mimeType: "audio/mp4", fileExtension: "m4a",
                    durationMs: 900
                ),
                answerID: UUID(), coupleID: server.coupleID,
                reserveOperation: operation(), finalizeOperation: operation()
            )
        }
    }

    private func operation() -> SyncClientOperation {
        SyncClientOperation(clientID: clientID, clientSequence: clock.next(), localCreatedAt: Date())
    }

    private func voice() -> ThreadChatVoicePayload {
        ThreadChatVoicePayload(
            messageID: UUID(), data: MediaUploadStub.recording, durationMs: 900,
            reserveOperation: operation(), finalizeOperation: operation()
        )
    }

    private func send(
        body: String = "", voice: ThreadChatVoicePayload? = nil, attachments: ThreadChatAttachmentsPayload? = nil,
        viewOnce: Bool = false, inNewChat: Bool = false
    ) async throws -> UUID {
        try await enqueue(.sendThreadMessage, SendChatMessagePayload(
            subject: .couple, coupleID: server.coupleID, threadID: inNewChat ? nil : UUID(), body: body,
            voice: voice, attachments: attachments, viewOnce: viewOnce
        ))
    }

    private func enqueue(_ kind: SyncPendingOperationKind, _ payload: some Encodable) async throws -> UUID {
        let operation = operation()
        try await outbox.enqueue(PendingSyncOperationRequest(
            ownerUserID: server.ownerUserID, operation: operation, operationKind: kind, idempotencyScope: "chat",
            requestData: try JSONEncoder().encode(payload), coupleID: server.coupleID
        ))
        return operation.id
    }
}

nonisolated final class UploadClock: Sendable {
    private let state = Mutex((now: Date(), sequence: Int64(0)))
    var now: Date { state.withLock(\.now) }

    func advance(by seconds: TimeInterval) {
        state.withLock { $0.now += seconds }
    }

    func next() -> Int64 {
        state.withLock { state in
            state.sequence += 1
            return state.sequence
        }
    }
}

/// iOS, as far as the uploads can tell.
nonisolated final class Carrier: UploadCarrying {
    private struct State {
        var ended: (@Sendable (UploadTicket, UploadOutcome, Int64) -> Void)?
        var stoodStill: (@Sendable (UploadTicket, URL) -> Bool)?
        var began: [UploadTicket] = []
        var files: [URL] = []
        var addresses: [URL] = []
        var cancelled: Set<UUID> = []
        var stopped: Set<UUID> = []
        var answersAtOnce = false
        var whenBegun: (@Sendable () -> Void)?
        var cancelDelay: Duration = .zero
        var left: [UploadTicket] = []
        var leftOutcome: UploadOutcome?
    }

    private let state = Mutex(State())

    init(closedWith left: [UploadTicket] = [], _ outcome: UploadOutcome? = nil) {
        state.withLock { ($0.left, $0.leftOutcome) = (left, outcome) }
    }

    var began: [UploadTicket] { state.withLock(\.began) }
    var files: [URL] { state.withLock(\.files) }
    var addresses: [URL] { state.withLock(\.addresses) }
    var cancelled: Set<UUID> { state.withLock(\.cancelled) }
    /// The files that stopped while the rest of their write went on.
    var stopped: Set<UUID> { state.withLock(\.stopped) }
    var answersAtOnce: Bool {
        get { state.withLock(\.answersAtOnce) }
        set { state.withLock { $0.answersAtOnce = newValue } }
    }

    /// Runs before the next file can start.
    var whenBegun: (@Sendable () -> Void)? {
        get { state.withLock(\.whenBegun) }
        set { state.withLock { $0.whenBegun = newValue } }
    }

    var cancelDelay: Duration {
        get { state.withLock(\.cancelDelay) }
        set { state.withLock { $0.cancelDelay = newValue } }
    }

    /// Ends the newest transfer of every file of `operation`.
    func finish(_ operation: UUID, _ outcome: UploadOutcome, sent: Int64 = 0) {
        let (tickets, ended) = state.withLock { ($0.began, $0.ended) }
        let newest = Dictionary(tickets.filter { $0.operation == operation }.map { ($0.asset, $0) }) { $1 }
        for ticket in newest.values { ended?(ticket, outcome, sent) }
    }

    func finish(_ ticket: UploadTicket, _ outcome: UploadOutcome) {
        state.withLock(\.ended)?(ticket, outcome, 0)
    }

    /// iOS doesn't get on with this one, which had sent `sent` bytes. It ends when a new one has started, or later
    /// without an `outcome`.
    func standStill(
        _ ticket: UploadTicket, sent: Int64, then outcome: UploadOutcome? = .lost(URLError.Code.cancelled.rawValue)
    ) {
        let state = state.withLock(\.self)
        guard let index = state.began.firstIndex(of: ticket) else { return }
        let isOver = state.stoodStill?(ticket, state.addresses[index]) ?? true
        if isOver, let outcome { state.ended?(ticket, outcome, sent) }
    }

    func connect(
        _ ended: @escaping @Sendable (UploadTicket, UploadOutcome, Int64) -> Void,
        stoodStill: @escaping @Sendable (UploadTicket, URL) -> Bool
    ) {
        state.withLock { ($0.ended, $0.stoodStill) = (ended, stoodStill) }
    }

    func begin(_ file: URL, to address: URL, ticket: UploadTicket) {
        let (ended, whenBegun) = state.withLock { state in
            state.began.append(ticket)
            state.files.append(file)
            state.addresses.append(address)
            return (state.answersAtOnce ? state.ended : nil, state.whenBegun)
        }
        whenBegun?()
        guard let ended else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            ended(ticket, .stored("kg2storage-id"), 0)
        }
    }

    var isHurrying: Bool { false }

    func underway(of _: Set<UploadTicket>) -> Set<UploadTicket> {
        let state = state.withLock(\.self)
        if let outcome = state.leftOutcome { state.left.forEach { state.ended?($0, outcome, 0) } }
        return []
    }

    func cancel(_ operations: Set<UUID>) async {
        state.withLock { $0.cancelled.formUnion(operations) }
        if !operations.isEmpty { try? await Task.sleep(for: cancelDelay) }
    }

    func stop(_ tickets: Set<UploadTicket>) {
        state.withLock { $0.stopped.formUnion(tickets.map(\.asset)) }
    }

    func receive(_: String) {}
    func release(_: UUID) {}
}
