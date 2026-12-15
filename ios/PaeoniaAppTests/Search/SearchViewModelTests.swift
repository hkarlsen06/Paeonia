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
            await model.begin(query: "birthday") {
                await gate.wait()
                return SearchLocalContent(stories: [story], historyIsPartial: true)
            }
        }
        #expect(await waitFor { await gate.isWaiting })
        #expect(model.phase == .searching)
        #expect(model.results.isEmpty)

        await gate.open()
        await opening.value
        #expect(await waitFor { model.phase == .finished })
        #expect(model.results.results(of: .story).map(\.destination) == [.story(story.id)])
        #expect(model.historyIsPartial)

        model.end()
        #expect(model.results.isEmpty)
        #expect(!model.historyIsPartial)
    }

    @Test func contentThatLoadsAfterSearchClosedIsDropped() async {
        let model = SearchViewModel()
        let gate = ContentGate()
        let opening = Task {
            await model.begin(query: "birthday") {
                await gate.wait()
                return SearchLocalContent(stories: [
                    Story(id: UUID(), authorUserID: UUID(), mediaAssetID: UUID(), caption: "Birthday", createdAt: .now),
                ])
            }
        }
        #expect(await waitFor { await gate.isWaiting })
        model.end()
        await gate.open()
        await opening.value

        model.query = "birthday"
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.results.isEmpty)
    }

    private func waitFor(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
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
