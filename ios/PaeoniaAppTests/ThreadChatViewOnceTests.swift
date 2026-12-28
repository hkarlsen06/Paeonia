import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ThreadChatViewOnceTests {
    @Test func aKeepAfterTheOpenKeepsTheCardUntilTheServerReturnsThePicture() async throws {
        let fixture = ChatTestFixture()
        let evictions = EvictionRecorder()
        let service = ThreadChatService(
            gateway: fixture.gateway, cache: fixture.cache, pendingOperationStore: fixture.pendingStore,
            mediaCache: evictions
        )
        let assetID = UUID()
        var unopened = fixture.partnerMessage(body: "")
        unopened.viewOnce = .unopened
        unopened.attachments = [ThreadChatAttachment(kind: .photo, mediaAssetID: assetID)]
        await fixture.cache.saveMessages([unopened], ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID)

        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: unopened, action: .open,
            operation: fixture.operationProvider.makeOperation()
        )
        // The server has heard of the open, so it sends the message without its photo.
        var opened = unopened
        opened.viewOnce = .opened
        opened.attachments = nil
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [opened])
        _ = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )
        let beforeKeep = try #require(await fixture.cachedMessages().first)
        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: beforeKeep, action: .save,
            operation: fixture.operationProvider.makeOperation()
        )

        let kept = try #require(await fixture.cachedMessages().first)
        #expect(kept.viewOnce == .opened)
        #expect(kept.savedByUserID == fixture.ownerUserID)

        let refreshed = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )
        #expect(refreshed.map(\.viewOnce) == [.opened])
        #expect(refreshed.map(\.savedByUserID) == [fixture.ownerUserID])
    }

    @Test func anUnopenedMessageKeptOnThisPhoneKeepsItsFile() async throws {
        let fixture = ChatTestFixture()
        let evictions = EvictionRecorder()
        let service = ThreadChatService(
            gateway: fixture.gateway, cache: fixture.cache, pendingOperationStore: fixture.pendingStore,
            mediaCache: evictions
        )
        let assetID = UUID()
        var unopened = fixture.partnerMessage(body: "")
        unopened.viewOnce = .unopened
        unopened.attachments = [ThreadChatAttachment(kind: .photo, mediaAssetID: assetID)]
        await fixture.cache.saveMessages([unopened], ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID)

        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: unopened, action: .open,
            operation: fixture.operationProvider.makeOperation()
        )
        let opened = try #require(await fixture.cachedMessages().first)
        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: opened, action: .save,
            operation: fixture.operationProvider.makeOperation()
        )
        // The server has heard of neither yet.
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [unopened])
        _ = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )

        #expect(await evictions.evicted.isEmpty)
    }

    // MARK: - Only what somebody saw counts

    @Test func aPictureBehindTheAppLockOpensOnlyAfterTheUnlock() async throws {
        let chat = ChatTestFixture()
        let viewing = try await Viewing(chat)
        // It was opened, then the person left. Back with Face ID turned away, the slow download ends.
        viewing.reveal.update(.covered, isCaptured: true)
        viewing.reveal.loaded()
        viewing.reveal.noteScreenshot()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!viewing.reveal.isPlaying)
        #expect(viewing.screenshots == 0)
        #expect(try await viewing.actions().isEmpty)
        #expect(await chat.cachedMessages().first?.viewOnce == .unopened)

        // The recording still runs at the unlock.
        viewing.reveal.update(.clear, isCaptured: true)
        #expect(await waitUntil { viewing.reveal.isPlaying })
        #expect(viewing.screenshots == 1)
        #expect(try await viewing.actions() == [.open])
        #expect(await chat.cachedMessages().first?.viewOnce == .opened)
    }

    @Test func aScreenshotOfTheLockIsNotOneOfThePicture() async throws {
        let viewing = try await Viewing(ChatTestFixture())
        viewing.reveal.update(.clear, isCaptured: false)
        viewing.reveal.loaded()
        #expect(await waitUntil { viewing.reveal.isPlaying })

        viewing.reveal.update(.covered, isCaptured: false)
        #expect(!viewing.reveal.isPlaying)
        viewing.reveal.noteScreenshot()
        viewing.reveal.update(.covered, isCaptured: true)
        #expect(viewing.screenshots == 0)

        // The app switcher still shows the picture.
        viewing.reveal.update(.behindSystem, isCaptured: false)
        #expect(viewing.reveal.isPlaying)
        viewing.reveal.noteScreenshot()
        viewing.reveal.noteScreenshot()
        #expect(viewing.screenshots == 1)
    }

    /// The viewer closes, or the App Lock covers it, while the phone saves the open.
    @Test(arguments: [true, false])
    func anOpenThatNobodySawIsTakenBack(closes: Bool) async throws {
        let chat = ChatTestFixture()
        let viewing = try await Viewing(chat)
        viewing.whileSaving = { reveal in
            if closes { reveal.close() } else { reveal.update(.covered, isCaptured: false) }
        }
        viewing.reveal.update(.clear, isCaptured: false)
        viewing.reveal.loaded()
        #expect(await waitUntil { viewing.reveal.stage == .waiting })

        #expect(!viewing.reveal.isOpened)
        #expect(try await viewing.actions().isEmpty)
        let kept = try #require(await chat.cachedMessages().first)
        #expect(kept.viewOnce == .unopened)
        #expect(kept.attachments?.isEmpty == false)

        viewing.whileSaving = nil
        viewing.reveal.update(.clear, isCaptured: false)
        if closes {
            try await Task.sleep(for: .milliseconds(50))
            #expect(!viewing.reveal.isOpened)
        } else {
            #expect(await waitUntil { viewing.reveal.isShowing })
            #expect(try await viewing.actions() == [.open])
        }
    }

    /// The sync had already picked the open up when the viewer closed. The message is used up, so its copy goes.
    @Test func anOpenThatWasSentAfterClosingLeavesNoCopy() async {
        var drops = 0
        var reveal: ThreadChatViewOnceReveal!
        reveal = ThreadChatViewOnceReveal(
            open: { show in
                reveal.close()
                return show() ? .shown : .sentUnseen
            },
            onScreenshot: {},
            onOpenedAfterClosing: { drops += 1 }
        )
        reveal.update(.clear, isCaptured: false)
        reveal.loaded()
        #expect(await waitUntil { reveal.stage == .openedUnseen })
        #expect(drops == 1)
    }

    /// One viewer over a chat with the partner's unopened photo. Only the server is missing.
    @MainActor
    private final class Viewing {
        private(set) var reveal: ThreadChatViewOnceReveal!
        private(set) var screenshots = 0
        /// Runs once the open is saved, just before the picture would show.
        var whileSaving: ((ThreadChatViewOnceReveal) -> Void)?
        private let chat: ChatTestFixture

        init(_ chat: ChatTestFixture) async throws {
            self.chat = chat
            var unopened = chat.partnerMessage(body: "")
            unopened.viewOnce = .unopened
            unopened.attachments = [ThreadChatAttachment(kind: .photo, mediaAssetID: UUID())]
            await chat.cache.saveMessages([unopened], ownerUserID: chat.ownerUserID, subjectID: unopened.subjectID)
            let viewModel = chat.makeViewModel()
            let message = unopened
            reveal = ThreadChatViewOnceReveal(
                open: { [unowned self] show in
                    await viewModel.openViewOnce(message) {
                        whileSaving?(reveal)
                        return show()
                    }
                },
                onScreenshot: { [unowned self] in screenshots += 1 }
            )
        }

        /// What waits to be sent.
        func actions() async throws -> [ThreadChatViewOnceAction] {
            await chat.makeService().pendingViewOnceActions(ownerUserID: chat.ownerUserID).map(\.action)
        }
    }
}
