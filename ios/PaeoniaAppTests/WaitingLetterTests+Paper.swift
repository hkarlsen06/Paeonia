import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The paper with Apple's own text view in a window, and the real file under it.
extension WaitingLetterTests {
    private struct Paper: View {
        let letter: WaitingLetterModel
        let pen = WaitingLetterPen()

        var body: some View {
            WaitingLetterField(
                beginning: letter.beginning, words: letter.unfinished.text, label: "", placeholder: "…",
                minHeight: 200, pen: pen, onWrite: letter.write, onFocusChange: { _ in }
            )
        }
    }

    /// Holding Delete can end with a delete that also takes the space before the person's words.
    @Test func anUndoBringsBackWordsDeletedAllTheWayToTheBeginning() async throws {
        let model = model()
        model.follow(.init(owner: owner))
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Paper(letter: model))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        #expect(await waitUntil { Self.paper(in: window) != nil })
        let view = try #require(Self.paper(in: window))
        let beginning = try #require(view.beginning) + " "
        let words = "the red boat"

        #expect(view.becomeFirstResponder())
        view.insertText(words)
        #expect(model.unfinished.text == words)
        // Typing and deleting are two steps to undo, as when a person does them.
        try await Task.sleep(for: .milliseconds(100))

        let range = NSRange(location: beginning.utf16.count - 1, length: words.utf16.count + 1)
        let isAllowed = view.delegate?.textView?(
            view, shouldChangeTextInRanges: [NSValue(range: range)], replacementText: ""
        )
        #expect(isAllowed == false)
        #expect(view.text == beginning)
        #expect(model.unfinished.text.isEmpty)
        try await Task.sleep(for: .milliseconds(100))

        view.undoManager?.undo()
        #expect(view.text == beginning + words)
        #expect(try store.letter(ownerUserID: owner)?.unfinished.text == words)
    }

    private static func paper(in view: UIView) -> WaitingLetterTextView? {
        view as? WaitingLetterTextView ?? view.subviews.lazy.compactMap { paper(in: $0) }.first
    }
}
