import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct SearchViewModelTests {
    @Test func aSearchTypedBeforeThePhonesContentLoadsWaitsForItInsteadOfFindingNothing() async {
        let model = SearchViewModel()
        let gate = ContentGate()
        let story = Story(
            id: UUID(), authorUserID: UUID(), mediaAssetID: UUID(),
            caption: "Birthday dinner", createdAt: .now
        )
        let opening = Task {
            await model.begin(query: "birthday", source: .init(load: { _ in
                await gate.wait()
                return SearchLocalContent(stories: [story], historyIsPartial: true)
            }))
        }
        #expect(await waitUntil { await gate.isWaiting })
        #expect(model.phase == .searching)
        #expect(model.results.isEmpty)

        await gate.open()
        await opening.value
        #expect(await waitUntil { model.phase == .finished })
        #expect(model.results.results(of: .story).map(\.destination) == [.story(story.id)])
        #expect(model.historyIsPartial)

        model.end()
        #expect(model.results.isEmpty)
        #expect(!model.historyIsPartial)
    }

    @Test(arguments: [LocalStoreDomain.mail, .coupleDates, .dailyChallenge])
    func aChangeOnThePhoneRefreshesAnOpenSearch(_ domain: LocalStoreDomain) async {
        let owner = UUID()
        let model = SearchViewModel()
        var reads = 0
        let watching = Task { await model.observeContentChanges(ownerUserID: owner) }
        defer { watching.cancel() }
        await model.begin(source: .init(load: { _ in
            reads += 1
            return SearchLocalContent()
        }))

        #expect(await waitUntil {
            if reads > 1 { return true }
            LocalStoreChanges.post(domain, ownerUserID: owner)
            return false
        })
    }

    @Test func contentThatLoadsAfterSearchClosedIsDropped() async {
        let model = SearchViewModel()
        let gate = ContentGate()
        let opening = Task {
            await model.begin(query: "birthday", source: .init(load: { _ in
                await gate.wait()
                return SearchLocalContent(stories: [
                    Story(id: UUID(), authorUserID: UUID(), mediaAssetID: UUID(), caption: "Birthday", createdAt: .now),
                ])
            }))
        }
        #expect(await waitUntil { await gate.isWaiting })
        model.end()
        await gate.open()
        await opening.value

        model.query = "birthday"
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.results.isEmpty)
    }

    @Test func nothingOlderIsReadBeforeTheServerHasSaidWhichTopicsThisPersonMaySee() async {
        let model = SearchViewModel()
        let gate = ContentGate()
        var isChecked = false
        var loads: [Bool] = []
        var reads = 0
        let opening = Task {
            await model.begin(query: "birthday", source: .init(
                load: { _ in
                    loads.append(isChecked)
                    return SearchLocalContent()
                },
                catchUp: {
                    await gate.wait()
                    isChecked = true
                    return true
                },
                readOlder: { _ in
                    #expect(isChecked)
                    reads += 1
                    return AsyncStream { $0.finish() }
                }
            ))
        }
        // Longer than the typing has to rest before older history is read.
        try? await Task.sleep(for: .milliseconds(600))
        #expect(loads == [false] && reads == 0 && model.isReadingOlder)

        await gate.open()
        await opening.value
        #expect(loads.last == true)
        #expect(await waitUntil { reads == 1 && !model.isReadingOlder })
    }

    @Test func typingBringsInOlderHistoryAndAWrongMatchComesBackToTheSameSearch() async {
        let model = SearchViewModel()
        let (pages, reader) = AsyncStream<OlderHistory>.makeStream()
        var reads = 0
        let source = SearchViewModel.Source(
            load: { older in
                let caption = older.isComplete ? "Birthday dinner" : "Lake"
                return SearchLocalContent(stories: [
                    Story(id: UUID(), authorUserID: UUID(), mediaAssetID: UUID(), caption: caption, createdAt: .now),
                ])
            },
            readOlder: { _ in
                reads += 1
                return pages
            }
        )
        await model.begin(source: source)
        #expect(!model.isReadingOlder)

        model.query = "birthday"
        #expect(model.isReadingOlder)
        #expect(await waitUntil { model.phase == .finished && reads == 1 })
        #expect(model.results.isEmpty)
        reader.yield(OlderHistory(coupleID: UUID(), isComplete: true))
        reader.finish()
        #expect(await waitUntil { !model.isReadingOlder && model.results.all.count == 1 })

        model.keepForReturn()
        model.end()
        await model.begin(source: SearchViewModel.Source(load: source.load))
        #expect(model.query == "birthday")
        model.end()
        await model.begin(source: SearchViewModel.Source(load: source.load))
        #expect(model.query.isEmpty)
    }

    /// Nobody has to close Search for a message that was taken back meanwhile to leave it.
    @Test func aChangedChatIsReadAgainAndALostConnectionReadsTheRestAgainToo() async {
        let owner = UUID()
        let model = SearchViewModel()
        let network = NetworkReconnectSignal(paths: { AsyncStream { $0.finish() } })
        var parts: [OlderHistoryPart] = []
        let watching = [
            Task { await model.observeContentChanges(ownerUserID: owner) },
            Task { await model.observeReconnects(of: network) },
        ]
        defer { watching.forEach { $0.cancel() } }
        await model.begin(source: .init(load: { _ in SearchLocalContent() }, readOlder: { part in
            parts.append(part)
            // The first read meets a lost connection.
            let history = OlderHistory(coupleID: owner, isComplete: parts.count > 1)
            return AsyncStream {
                $0.yield(history)
                $0.finish()
            }
        }))
        LocalStoreChanges.post(.threadChat, ownerUserID: owner)
        network.notifyForegrounded()
        try? await Task.sleep(for: .milliseconds(600))
        // Nobody has searched for anything yet.
        #expect(parts.isEmpty)

        model.query = "birthday"
        #expect(await waitUntil { parts == [.everything] && !model.isReadingOlder })
        network.notifyForegrounded()
        #expect(await waitUntil { parts == [.everything, .everything] && !model.isReadingOlder })

        LocalStoreChanges.post(.threadChat, ownerUserID: owner)
        #expect(await waitUntil { parts == [.everything, .everything, .chats] })
        #expect(!model.isReadingOlder)
        // Everything else was read, so coming back asks for the chats alone.
        network.notifyForegrounded()
        #expect(await waitUntil { parts == [.everything, .everything, .chats, .chats] })
        model.end()
    }
}

private actor ContentGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}
