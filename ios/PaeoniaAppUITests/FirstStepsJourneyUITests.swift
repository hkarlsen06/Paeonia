import XCTest

/// Home's "Things to try together" card after the first day, run through the real root in
/// the paired local flow. A row opens its feature, and a swipe to the left hides the card.
final class FirstStepsJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testARowOpensItsTabAndASwipeHidesTheCard() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments += ["-paeonia-scenario-first-memory"]
        app.launch()

        // With five tabs the system tab bar drops the tabs' accessibility identifiers, so
        // the tabs are found by place: us, questions, games, memories, settings.
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        let usTab = tabBar.buttons.element(boundBy: 0)
        let memoriesTab = tabBar.buttons.element(boundBy: 3)

        let memoryRow = app.buttons["home.firstSteps.memory"]
        XCTAssertTrue(memoryRow.waitForExistence(timeout: 10))
        scrollUntilHittable(memoryRow, in: app)
        memoryRow.tap()
        let cancelEditor = app.buttons["memories.editor.cancel"]
        XCTAssertTrue(cancelEditor.waitForExistence(timeout: 5))
        cancelEditor.tap()
        XCTAssertTrue(memoriesTab.waitForSelection(timeout: 5))

        usTab.tap()
        XCTAssertTrue(memoryRow.waitForExistence(timeout: 5))
        scrollUntilHittable(memoryRow, in: app)
        // A short swipe only shows the card's button. A full swipe runs it. The drag
        // starts clear of the right edge, which opens the chat.
        memoryRow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: memoryRow.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)))
        XCTAssertTrue(memoryRow.waitForNonExistence(timeout: 5))
        XCTAssertFalse(memoriesTab.isSelected, "the swipe never also taps the row under it")
    }

    @MainActor
    func testUnfinishedCountdownOpensItsEditorDirectly() {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launch()
        // The checklist starts loading after the paired shell finishes appearing.
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        XCTAssertTrue(tabs.buttons.element(boundBy: 0).isSelected)
        let row = app.buttons["home.firstSteps.countdown"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        scrollUntilHittable(row, in: app)
        row.tap()
        XCTAssertTrue(app.buttons["countdown.editor.cancel"].waitForExistence(timeout: 5))
    }

    /// The card sits under today's question, which can push it below the fold.
    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication) {
        // Returning from another tab preserves Home's scroll position. The header may be above us.
        for _ in 0..<12 where !element.isHittable {
            if element.frame.midY < app.windows.firstMatch.frame.midY { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }
}

private extension XCUIElement {
    func waitForSelection(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
