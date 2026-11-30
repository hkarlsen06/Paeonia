import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct StoryRetainedContentTests {
    @Test func aNoteSavedDuringNewTypingKeepsTheEditorOpenAndTheNewTextRetryable() async {
        let gateway = FakeStoriesGateway()
        let gate = StoryNoteSaveGate()
        await gateway.runBeforeAnswer { await gate.hold() }
        let model = StoriesViewModel(
            cache: InMemoryStoriesCache(),
            gateway: gateway,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        await model.configure(ownerUserID: UUID(), coupleID: UUID())
        let draft = StoryNoteDraft(text: "Earlier note")
        let saving = Task { await draft.save(using: model) }
        #expect(await waitUntil { await gate.isHeld })
        draft.text = "Earlier note with the new sentence"
        await gate.resume()
        #expect(await !saving.value)
        #expect(draft.text == "Earlier note with the new sentence")
        #expect(await gateway.noteTexts == ["Earlier note"])
        await gateway.runBeforeAnswer {}
        #expect(await draft.save(using: model))
        #expect(await gateway.noteTexts == ["Earlier note", "Earlier note with the new sentence"])
    }
    @Test(arguments: [false, true])
    func completedNoteSaveUpdatesTheBaselineWhileOriginalTextIsTypedAgain(removing: Bool) async {
        let gateway = FakeStoriesGateway()
        let gate = StoryNoteSaveGate()
        await gateway.runBeforeAnswer { await gate.hold() }
        let model = StoriesViewModel(
            cache: InMemoryStoriesCache(),
            gateway: gateway,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        await model.configure(ownerUserID: UUID(), coupleID: UUID())
        let draft = StoryNoteDraft(text: "Original note")
        draft.text = "Replacement note"
        let saving = Task { await draft.save(using: model, submitting: removing ? "" : draft.text) }
        #expect(await waitUntil { await gate.isHeld })
        draft.text = "Original note"
        await gate.resume()
        #expect(await !saving.value)
        #expect(draft.canShare)
        #expect(draft.savedText == (removing ? nil : "Replacement note"))
        await gateway.runBeforeAnswer {}
        #expect(await draft.save(using: model))
        #expect(draft.savedText == "Original note")
        #expect(!draft.canShare)
    }
}

private actor StoryNoteSaveGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isHeld: Bool { continuation != nil }
    func hold() async { await withCheckedContinuation { continuation = $0 } }
    func resume() { continuation?.resume(); continuation = nil }
}
