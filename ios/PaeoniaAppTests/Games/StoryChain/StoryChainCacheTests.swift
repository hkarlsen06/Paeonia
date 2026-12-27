import Foundation
import Testing
@testable import PaeoniaApp

/// What the Story Chain cache keeps and in which order it takes the answers it
/// gets. Each test runs on the in-memory cache and on the file cache.
struct StoryChainCacheTests {
    private typealias Fixture = StoryChainFixture

    private let me = Fixture.me

    /// A state of the current game at `version`, with the story it is writing.
    private func state(version: Int, turn: UUID = Fixture.me) -> RemoteStoryChainState {
        Fixture.state(
            Fixture.game(.writing, turn: turn, version: version),
            current: Fixture.story(.writing, lines: Fixture.lines(version, starter: Fixture.partner))
        )
    }

    private func eachCache(_ body: (any StoryChainCaching) async throws -> Void) async rethrows {
        try await body(FileStoryChainCache.inMemory())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(FileStoryChainCache(directoryURL: directory))
    }

    // MARK: Never older

    @Test func aLiveStateBehindTheOneKeptIsNotTaken() async {
        await eachCache { cache in
            await cache.saveState(state(version: 5), ownerUserID: me)

            // A live update sent before the move this phone already read arrives late.
            await cache.saveState(state(version: 3), ownerUserID: me)

            #expect(await cache.document(ownerUserID: me).state == state(version: 5))
        }
    }

    @Test func aNewerLiveStateReplacesTheOneKept() async {
        await eachCache { cache in
            await cache.saveState(state(version: 3), ownerUserID: me)
            await cache.saveState(state(version: 4), ownerUserID: me)
            await cache.saveState(state(version: 4, turn: Fixture.partner), ownerUserID: me)

            #expect(await cache.document(ownerUserID: me).state == state(version: 4, turn: Fixture.partner))
        }
    }

    // MARK: One-shot reads

    @Test func aOneShotReadWithNoLiveWriteInBetweenIsSaved() async throws {
        let gateway = ScriptedStoryChainDataGateway()
        gateway.setStateToLoad(state(version: 2))
        try await eachCache { cache in
            let matched = try await cache.fetchState(from: gateway, ownerUserID: me)

            #expect(matched)
            #expect(await cache.document(ownerUserID: me).state == state(version: 2))
        }
    }

    @Test func aReadForAnotherPersonIsNotSaved() async throws {
        let gateway = ScriptedStoryChainDataGateway()
        gateway.setStateToLoad(state(version: 2))
        try await eachCache { cache in
            let matched = try await cache.fetchState(from: gateway, ownerUserID: UUID())

            #expect(!matched)
            #expect(await cache.document(ownerUserID: me).state == nil)
        }
    }

    @Test func aFailedReadThrowsAndSavesNothing() async {
        let gateway = ScriptedStoryChainDataGateway()
        gateway.fail("load")
        gateway.setStateToLoad(state(version: 2))
        await eachCache { cache in
            var didThrow = false
            do {
                _ = try await cache.fetchState(from: gateway, ownerUserID: me)
            } catch {
                didThrow = true
            }

            #expect(didThrow)
            #expect(await cache.document(ownerUserID: me).state == nil)
        }
    }

    @Test func aReadThatStartedBeforeALiveWriteIsSavedWhenItIsNewerByVersion() async {
        await eachCache { cache in
            let ticket = await cache.beginFetch()
            await cache.saveState(state(version: 3), ownerUserID: me)

            // The server moved on after the live update, so the read is the newer one.
            let saved = await cache.saveFetchedState(state(version: 4), ownerUserID: me, ticket: ticket)

            #expect(saved)
            #expect(await cache.document(ownerUserID: me).state == state(version: 4))
        }
    }

    @Test func anOlderReadThatAnswersLastDoesNotReplaceANewerOne() async {
        await eachCache { cache in
            let first = await cache.beginFetch()
            let second = await cache.beginFetch()
            await cache.saveFetchedState(state(version: 4), ownerUserID: me, ticket: second)

            let sameVersion = state(version: 4, turn: Fixture.partner)
            let savedOlder = await cache.saveFetchedState(sameVersion, ownerUserID: me, ticket: first)

            #expect(!savedOlder)
            #expect(await cache.document(ownerUserID: me).state == state(version: 4))
        }
    }

    @Test func aReadBehindTheKeptStateIsNotSavedEvenAsTheLatestRead() async {
        await eachCache { cache in
            await cache.saveState(state(version: 6), ownerUserID: me)
            let ticket = await cache.beginFetch()

            let saved = await cache.saveFetchedState(state(version: 5), ownerUserID: me, ticket: ticket)

            #expect(!saved)
            #expect(await cache.document(ownerUserID: me).state == state(version: 6))
        }
    }

    @Test func aReadThatWasOnItsWayDuringAPurgeIsNotSaved() async {
        await eachCache { cache in
            let ticket = await cache.beginFetch()
            await cache.clearAll()

            let saved = await cache.saveFetchedState(state(version: 2), ownerUserID: me, ticket: ticket)

            #expect(!saved)
            #expect(await cache.document(ownerUserID: me).state == nil)
        }
    }

    // MARK: People

    @Test func theDocumentOfOnePersonIsNeverReadByAnother() async {
        await eachCache { cache in
            await cache.saveState(state(version: 2), ownerUserID: me)
            await cache.saveHistoryFirstPage(
                RemoteStoryChainHistoryPage(stories: [storyChainHistoryItem(1)], nextBeforeStoryNumber: nil),
                ownerUserID: me
            )
            await cache.recordNotice(.moveRejected, ownerUserID: me)

            #expect(await cache.document(ownerUserID: Fixture.partner) == StoryChainLocalDocument())
            #expect(await cache.takeNotices(ownerUserID: Fixture.partner).isEmpty)
        }
    }

    @Test func clearAllRemovesEverything() async {
        await eachCache { cache in
            await cache.saveState(state(version: 2), ownerUserID: me)
            await cache.recordNotice(.moveRejected, ownerUserID: me)

            await cache.clearAll()

            #expect(await cache.document(ownerUserID: me) == StoryChainLocalDocument())
        }
    }

    /// A file as 1.0.x and 1.1 wrote it, which says nothing about the couple of the words.
    @Test func aFileFromAnEarlierVersionKeepsItsUnsentWords() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = """
        {"schemaVersion":3,"ownerUserID":"\(me.uuidString)","document":\
        {"notices":[],"draft":"The lighthouse","rescuedLines":["Someone knocked."]}}
        """
        try Data(file.utf8).write(to: directory.appending(path: "\(me.uuidString.lowercased()).json"))

        let document = await FileStoryChainCache(directoryURL: directory).document(ownerUserID: me)
        #expect(document.draft == "The lighthouse")
        #expect(document.rescuedLines == ["Someone knocked."])
    }

    @Test func hiddenWordsNeverReachAnotherCouple() async {
        await eachCache { cache in
            await cache.saveState(state(version: 2), ownerUserID: me)
            await cache.saveDraft("The lighthouse", ownerUserID: me)
            await cache.hideStories()
            #expect(await cache.document(ownerUserID: me).draft == "The lighthouse")

            await cache.saveState(
                RemoteStoryChainState(
                    userID: me, partnerUserID: UUID(), coupleID: UUID(), dataEpoch: "1", game: nil,
                    openingChoices: nil, wordChoices: nil
                ),
                ownerUserID: me
            )
            #expect(await cache.document(ownerUserID: me).draft == nil)
        }
    }

    // MARK: Notices

    @Test func aNoticeIsKeptOnceAndTakenOnce() async {
        await eachCache { cache in
            await cache.recordNotice(.moveRejected, ownerUserID: me)
            await cache.recordNotice(.moveRejected, ownerUserID: me)

            #expect(await cache.takeNotices(ownerUserID: me) == [.moveRejected])
            #expect(await cache.takeNotices(ownerUserID: me).isEmpty)
        }
    }

    // MARK: On disk

    @Test func theFileCacheKeepsTheWholeDocumentBetweenLaunches() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = storyChainHistoryPage([2], next: 2)
        let first = FileStoryChainCache(directoryURL: directory)
        await first.saveState(state(version: 3), ownerUserID: me)
        await first.saveHistoryFirstPage(page, ownerUserID: me)
        await first.recordNotice(.moveRejected, ownerUserID: me)

        let next = await FileStoryChainCache(directoryURL: directory).document(ownerUserID: me)

        #expect(next.state == state(version: 3))
        #expect(next.historyFirstPage == page)
        #expect(next.notices == [.moveRejected])
    }

    @Test func aFileMovedToAnotherPersonsNameReadsAsEmpty() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoryChainCache(directoryURL: directory)
        await cache.saveState(state(version: 3), ownerUserID: me)
        try FileManager.default.moveItem(
            at: directory.appendingPathComponent(me.uuidString.lowercased() + ".json"),
            to: directory.appendingPathComponent(Fixture.partner.uuidString.lowercased() + ".json")
        )

        #expect(await cache.document(ownerUserID: Fixture.partner) == StoryChainLocalDocument())
    }
}
