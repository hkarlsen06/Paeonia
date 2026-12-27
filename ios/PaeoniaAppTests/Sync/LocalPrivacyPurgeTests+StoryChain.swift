import Foundation
import Testing
@testable import PaeoniaApp

extension LocalPrivacyPurgeTests {
    /// A line half written, and one the server refused, when a purge runs. The app has been closed since.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func unsentStoryLinesWaitOutALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        typealias Story = StoryChainFixture
        let directory = URL.temporaryDirectory.appending(path: "StoryPurge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = Story.state(
            Story.game(.writing, turn: Story.me, version: 3),
            current: Story.story(.writing, lines: Story.lines(3, starter: Story.partner))
        )
        let stories = directory.appending(path: "stories")
        let before = FileStoryChainCache(directoryURL: stories)
        await before.saveState(shared, ownerUserID: Story.me)
        await before.saveHistoryFirstPage(storyChainHistoryPage([2], next: 2), ownerUserID: Story.me)
        await before.saveDraft("The lighthouse", ownerUserID: Story.me)
        try await before.rescueLines(["Someone knocked."], ownerUserID: Story.me)

        // A launch that finds the lapse has read nothing of the game yet.
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: directory.appending(path: "memory"),
            storyChain: FileStoryChainCache(directoryURL: stories)
        )
        #expect(await fixture.purger.purge(ownerUserID: Story.me, scope: scope) == .completed)

        let after = FileStoryChainCache(directoryURL: stories)
        let kept = await after.document(ownerUserID: Story.me)
        #expect(kept.state == nil)
        #expect(kept.historyFirstPage == nil)
        let onDisk = try? FileManager.default.contentsOfDirectory(at: stories, includingPropertiesForKeys: nil)
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(onDisk?.contains("Line 1.") != true)
        guard scope == .relationshipAccessHidden else {
            #expect(kept == StoryChainLocalDocument())
            return
        }

        // Premium is back, and the game answers again.
        await after.saveState(shared, ownerUserID: Story.me)
        let renewed = await after.document(ownerUserID: Story.me)
        #expect(renewed.draft == "The lighthouse")
        #expect(renewed.rescuedLines == ["Someone knocked."])
    }
}
