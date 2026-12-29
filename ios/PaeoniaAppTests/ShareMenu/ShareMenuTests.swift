import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// What iOS's share menu hands over: from the extension's own writer, over the app group and the keychain, to the
/// app's outbox and memories. It must arrive once, in order, at the ticked places, and only in the couple it was
/// shared in. It may be opened by nobody else, and nothing of it may stay behind.
@MainActor @Suite(.serialized)
struct ShareMenuTests {
    private let account = CameraSender.Account(userID: UUID(), coupleID: UUID())
    private let question = UUID()

    // MARK: - Where it goes

    /// Six pictures are a message with four and one with two, because a message holds four.
    @Test func picturesGoOnceToEveryTickedPlaceInTheOrderTheyWerePicked() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 6, to: [.justUs, .story, .memories, .question(question)])
        #expect(await phone.takeIn())

        let messages = try await phone.messages()
        for subject in [ThreadChatSubject.couple, .question(question)] {
            let sent = messages.filter { $0.subject == subject }.map(\.message)
            #expect(sent.map { ($0.attachments ?? []).compactMap { ShareMenuPhone.number(of: $0.localBytes) } }
                == [[0, 1, 2, 3], [4, 5]])
            #expect(sent.allSatisfy { $0.viewOnce == nil })
        }
        #expect(try await phone.uploads(of: .postStory).map(ShareMenuPhone.number) == [0, 1, 2, 3, 4, 5])
        #expect(try await phone.uploads(of: .createMemory).map(ShareMenuPhone.number) == [0, 1, 2, 3, 4, 5])
        #expect(try await phone.memories.load(ownerUserID: account.userID).count == 1)
        #expect(try await phone.queued().allSatisfy { $0.coupleID == account.coupleID })
        #expect(phone.waiting.isEmpty)
    }

    @Test func aLinkIsAnOrdinaryMessage() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "A page\nhttps://example.org/a")
        #expect(await phone.takeIn())
        #expect(try await phone.messages().map(\.message.body) == ["A page\nhttps://example.org/a"])
    }

    /// Sealed in pieces as the share menu makes it small, and put together again without the encoder, which iOS stops
    /// while the app is in the background.
    @Test func aVideoComesOutWhole() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.shareVideo(seconds: 5, to: [.justUs])
        #expect(await phone.takeIn())
        let video = try #require(try await phone.messages().first?.message.attachments?.first)
        let file = try #require(video.localFileURL)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(video.kind == .video)
        #expect(video.width == 160 && video.height == 120)
        #expect(abs((video.durationMs ?? 0) - 5_000) < 200)
        #expect(try await ShareMenuPhone.frames(in: file) == 50)
    }

    // MARK: - Once

    enum Closing: CaseIterable { case beforeItWasNoted, inTheMiddle, afterItWasNoted }

    /// The app closed after it had queued the parcel. The next opening finds that at once, before the queue runs.
    @Test(arguments: Closing.allCases) func aParcelThatIsStillThereIsNotSentAgain(closing: Closing) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 2, to: [.justUs, .memories])
        let copy = try phone.copyWaiting()
        #expect(await phone.takeIn())
        let queued = try await phone.queued().map(\.operation.id)

        try phone.putBack(copy)
        if closing != .afterItWasNoted { phone.forgetTaken() }
        if closing == .inTheMiddle { for _ in 0..<3 { phone.closeInTheMiddle() } }
        await phone.takeIn()
        #expect(try await phone.queued().map(\.operation.id) == queued)
        #expect(phone.waiting.isEmpty)
        #expect(!phone.tellsOfSomethingLost())
    }

    /// iOS starts the app for the share at the moment the person opens it.
    @Test func twoAtTheSameTimeSendOnce() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 1, to: [.justUs])
        async let first = phone.takeIn()
        // The try that also takes one that is held back, or the first one's own note would stop this one.
        async let second = phone.takeIn(hasSettled: true)
        _ = await (first, second)
        #expect(try await phone.queued().count == 1)
    }

    // MARK: - Before the first unlock

    /// Every push asks whether something waits, also for a person who never shares anything. After a restart that is
    /// before the phone is unlocked, and opening the database then stops the app.
    @Test func thePhoneIsAskedForItsDatabaseOnlyWhenSomethingWaits() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        phone.canReadDatabase = false
        #expect(!phone.inbox.hasWaiting)
        #expect(await !phone.takeIn())
        try await phone.share(text: "Hi")
        #expect(phone.inbox.hasWaiting)
        #expect(phone.databaseOpenings == 0)

        #expect(await !phone.takeIn())
        #expect(phone.waiting.count == 1)
        #expect(!phone.tellsOfSomethingLost())
        phone.canReadDatabase = true
        #expect(await phone.takeIn())
        #expect(try await phone.queued().count == 1)
    }

    // MARK: - Only this couple

    /// Signing out, deleting the account and leaving the couple, through the app's own purge.
    @Test(arguments: [
        .departingUser, .relationshipContentPurged(clearAccessSnapshot: true),
        .relationshipContentPurged(clearAccessSnapshot: false),
    ] as [LocalPrivacyPurgeScope])
    func nothingWaitsAfterASignOutOrABreakup(scope: LocalPrivacyPurgeScope) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 1, to: [.justUs])
        let copy = try phone.copyWaiting()
        let shared = Set(phone.waiting.map(\.parcel))
        try await phone.purge(scope)
        #expect(phone.stopped.parcels.withLock { $0 } == shared)
        #expect(!FileManager.default.fileExists(atPath: phone.root.path))
        #expect(try phone.store.readKey() == nil)
        #expect(try phone.store.door.read() == nil)

        // The same person in the same couple again. The old parcel can't be opened, even if it had stayed.
        try phone.openDoor()
        try phone.putBack(copy)
        #expect(await !phone.takeIn())
        #expect(try await phone.queued().isEmpty)
        #expect(phone.waiting.isEmpty)
    }

    /// Neither another couple nor another person on the same phone gets it, also when the purge never ran.
    @Test(arguments: [true, false]) func somebodyElseNeverGetsIt(samePerson: Bool) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 1, to: [.justUs, .story, .memories])
        phone.account = CameraSender.Account(userID: samePerson ? account.userID : UUID(), coupleID: UUID())
        #expect(await !phone.takeIn())
        #expect(phone.waiting.isEmpty)
        try phone.openDoor()
        #expect(await !phone.takeIn())
        #expect(try await phone.queued().isEmpty)
        #expect(try await phone.memories.load(ownerUserID: phone.account.userID).isEmpty)
    }

    /// The share menu was open while the couple ended or the subscription lapsed.
    @Test func aClosedDoorTakesNothing() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        let door = try phone.readDoor()
        try phone.store.close()
        await #expect(throws: (any Error).self) { try await phone.share(photos: 1, to: [.justUs], through: door) }
        #expect(phone.waiting.isEmpty)
        #expect(phone.files.isEmpty)
    }

    // MARK: - The subscription

    /// It waits through the lapse. Back within a day it goes by itself, and later it is up to the person.
    @Test(arguments: [23.0, 25.0]) func whatWaitedThroughALapseGoesOnlyWithinADay(hours: Double) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Hi", at: .now.addingTimeInterval(-hours * 3_600))
        try await phone.purge(.relationshipAccessHidden)
        #expect(phone.store.folder?.openDoor == nil)
        // The questions' titles lie there.
        #expect(try phone.store.door.read() == nil)
        #expect(phone.waiting.count == 1)

        try phone.openDoor()
        #expect(await phone.takeIn())
        #expect(try await phone.queued().map { $0.hasMissedItsDay() } == [hours > 24])
    }

    /// Without a lapse it goes however long it waited, as everything else in the app does.
    @Test func aLongWaitAloneStopsNothing() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Hi", at: .now.addingTimeInterval(-50 * 3_600))
        #expect(await phone.takeIn())
        #expect(try await phone.queued().map { $0.hasMissedItsDay() } == [false])
    }

    // MARK: - Nobody else can change it

    enum Change: CaseIterable { case flipped, cut, gone, swapped, anotherManifest, anotherParcel }

    /// Something with access to the app group changed the parcel, or a file in it broke. A changed file goes nowhere,
    /// the ones beside it still go, and the person is told. Without its own list of places, nothing goes.
    @Test(arguments: Change.allCases) func aChangedFileIsNeverSent(change: Change) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 2, to: [.justUs])
        try await phone.share(photos: 2, to: [.story])
        let (first, second) = (phone.waiting[0].folder, phone.waiting[1].folder)
        let files = FileManager.default
        switch change {
        case .flipped:
            var data = try Data(contentsOf: first.appending(path: "1"))
            data[data.count / 2] ^= 1
            try data.write(to: first.appending(path: "1"))
        case .cut:
            let data = try Data(contentsOf: first.appending(path: "1"))
            try data.dropLast(20).write(to: first.appending(path: "1"))
        case .gone:
            try files.removeItem(at: first.appending(path: "1"))
        case .swapped:
            try files.moveItem(at: first.appending(path: "0"), to: first.appending(path: "x"))
            try files.moveItem(at: first.appending(path: "1"), to: first.appending(path: "0"))
            try files.moveItem(at: first.appending(path: "x"), to: first.appending(path: "1"))
        case .anotherManifest:
            try files.removeItem(at: first.appending(path: ShareFolder.manifest))
            try files.copyItem(
                at: second.appending(path: ShareFolder.manifest), to: first.appending(path: ShareFolder.manifest))
        case .anotherParcel:
            try files.removeItem(at: first.appending(path: "0"))
            try files.copyItem(at: second.appending(path: "0"), to: first.appending(path: "0"))
        }
        await phone.takeIn()
        let sent = try await phone.messages().map(\.message).flatMap { $0.attachments ?? [] }
        let left: [Int] = switch change {
        case .flipped, .cut, .gone: [0]
        case .anotherParcel: [1]
        case .swapped, .anotherManifest: []
        }
        #expect(sent.compactMap { ShareMenuPhone.number(of: $0.localBytes) } == left)
        // The other parcel is whole.
        #expect(try await phone.uploads(of: .postStory).count == 2)
        #expect(phone.waiting.isEmpty)
        #expect(phone.tellsOfSomethingLost())
        #expect(!phone.tellsOfSomethingLost())
    }

    // MARK: - When it fails

    /// A film can't be copied to the chat after it went to the story, as on a full phone. Nothing is queued, nothing
    /// is lost, and the next chance sends it all.
    @Test func aFailureThatPassesLosesNothing() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.shareVideo(to: [.story, .justUs])
        phone.losesItsFiles = true
        #expect(await !phone.takeIn())
        #expect(try await phone.queued().isEmpty)
        #expect(phone.waiting.count == 1)
        #expect(!phone.tellsOfSomethingLost())

        phone.losesItsFiles = false
        #expect(await phone.takeIn())
        #expect(try await phone.queued().count == 2)
        #expect(phone.waiting.isEmpty)
    }

    /// Several tries on one day count once, and days without a try, such as ten without a subscription, don't count.
    @Test func itGivesUpAfterSevenDaysOfFailures() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.shareVideo(to: [.story, .justUs])
        phone.losesItsFiles = true
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now))
        for day in [0, 0, 0, 11, 12, 13, 14, 15] {
            let date = try #require(Calendar.current.date(byAdding: .day, value: day, to: noon))
            await phone.takeIn(now: date)
            #expect(phone.waiting.count == 1, "day \(day)")
        }
        await phone.takeIn(now: try #require(Calendar.current.date(byAdding: .day, value: 16, to: noon)))
        #expect(phone.waiting.isEmpty)
        #expect(try await phone.queued().isEmpty)
        #expect(phone.tellsOfSomethingLost())
    }

    /// A parcel that makes the app crash must not keep Paeonia from opening.
    @Test func aParcelThatClosesTheAppWaitsAndIsGivenUpTheThirdTime() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Hi")
        for _ in 0..<2 {
            phone.closeInTheMiddle()
            #expect(await !phone.takeIn())
            #expect(phone.waiting.count == 1)
        }
        phone.closeInTheMiddle()
        await phone.takeIn(hasSettled: true)
        #expect(phone.waiting.isEmpty)
        #expect(try await phone.queued().isEmpty)
        #expect(phone.tellsOfSomethingLost())
    }

    /// iOS closes an app in the background when its time is up or the phone needs the memory. The parcel is fine.
    @Test func closingInTheBackgroundOnlyHoldsItBack() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Hi")
        phone.isOnScreen = false
        for _ in 0..<5 { phone.closeInTheMiddle() }
        #expect(await !phone.takeIn())
        #expect(phone.waiting.count == 1)

        phone.isOnScreen = true
        #expect(await phone.takeIn(hasSettled: true))
        #expect(try await phone.queued().count == 1)
        #expect(!phone.tellsOfSomethingLost())
    }

    /// The person leaves Paeonia in the middle of a try, and then swipes it away.
    @Test func leavingTheAppIsNotACrash() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Hi")
        let (center, folder) = (NotificationCenter(), ShareFolder(root: phone.root))
        let parcel = try #require(phone.waiting.first?.parcel)
        let attempt = ShareTry(parcel, in: folder, isOnScreen: true, center: center)
        #expect(folder.tries(of: parcel).crashes == 1)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(folder.tries(of: parcel) == ShareTries())
        attempt.end()
        #expect(await phone.takeIn())
    }

    /// Everything in the app group is sealed, also the words and the places, and nothing is left when it is sent.
    @Test func nothingReadableLiesInTheAppGroup() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(text: "Meet me at the pier")
        try await phone.share(photos: 1, to: [.memories], title: "Our summer")
        let photo = ShareMenuPhone.photo(0)
        for file in phone.files {
            let data = try Data(contentsOf: file)
            for secret in [Data("pier".utf8), Data("summer".utf8), Data("justUs".utf8), photo.suffix(64)] {
                #expect(!data.contains(secret), "\(file.lastPathComponent)")
            }
        }
        #expect(await phone.takeIn())
        #expect(phone.files.map(\.lastPathComponent) == ["door"])
    }
}
