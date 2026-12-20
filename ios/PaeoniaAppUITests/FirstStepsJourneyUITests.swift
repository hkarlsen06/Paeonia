import XCTest

/// Home's "Things to try together" card after the first day, run through the real root in
/// the paired local flow. A row opens its feature, and a swipe to the left hides the card.
final class FirstStepsJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testInviterLandsOnTheChecklistAndOneTapOpensJustUs() {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments = ["-paeonia-scenario-new-inviter", "-paeonia-scenario-hide-controls", "YES"]
        app.launch()

        let intro = app.buttons["pairingCelebration.intro"]
        if intro.waitForExistence(timeout: 4) { intro.tap() }
        let next = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 12))
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        next.tap()

        let row = app.buttons["home.firstSteps.countdown"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertEqual(row.frame.midY, app.frame.midY, accuracy: app.frame.height * 0.13)
            XCTAssertTrue(app.buttons["home.firstSteps.topic"].isHittable)
        }
        let chat = app.buttons["home.justUs"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        chat.tap()
        let composer = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
    }

    @MainActor
    func testARowOpensItsTabAndASwipeHidesTheCard() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments += ["-paeonia-scenario-first-memory"]
        leaveDraftInEarlierScenario(app)
        app.launch()

        let usTab = app.mainTabButton(.us)
        let memoriesTab = app.mainTabButton(.memories)
        XCTAssertTrue(usTab.waitForExistence(timeout: 10))

        let memoryRow = app.buttons["home.firstSteps.memory"]
        XCTAssertTrue(memoryRow.waitForExistence(timeout: 10))
        scrollUntilHittable(memoryRow, in: app)
        memoryRow.tap()
        let cancelEditor = app.buttons["memories.editor.cancel"]
        XCTAssertTrue(cancelEditor.waitForExistence(timeout: 5))
        cancelEditor.tap()
        XCTAssertTrue(cancelEditor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(memoriesTab.waitForSelection(timeout: 5))

        usTab.tap()
        XCTAssertTrue(usTab.waitForSelection(timeout: 5))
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
        let usTab = app.mainTabButton(.us)
        XCTAssertTrue(usTab.waitForExistence(timeout: 10))
        XCTAssertTrue(usTab.isSelected)
        let row = app.buttons["home.firstSteps.countdown"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        scrollUntilHittable(row, in: app)
        row.tap()
        XCTAssertTrue(app.buttons["countdown.editor.cancel"].waitForExistence(timeout: 5))
    }

    /// A draft in one developer flow used to leak into the next. That made an empty
    /// editor prompt to keep or delete the previous scenario’s work on Cancel.
    @MainActor
    private func leaveDraftInEarlierScenario(_ app: XCUIApplication) {
        app.launch()
        let row = app.buttons["home.firstSteps.memory"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        scrollUntilHittable(row, in: app)
        row.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("A winter walk")
        let cancel = app.buttons["memories.editor.cancel"]
        cancel.tap()
        let keep = app.alerts.buttons.matching(identifier: "memories.editor.draftCancel.keep").firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        app.terminate()
    }

    /// The card sits under today's question, which can push it below the fold.
    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication) {
        // Returning from another tab preserves Home's scroll position. The header may be above us.
        let window = app.windows.firstMatch.frame
        let cards = app.scrollViews.containing(.button, identifier: element.identifier).firstMatch
        for _ in 0..<12 {
            // iPad can't calculate a hit point for a row entirely below the window.
            let frame = element.frame
            if window.contains(CGPoint(x: frame.midX, y: frame.midY)), element.isHittable { return }
            // In landscape the map occupies the middle of the window.
            if frame.midY < window.midY { cards.swipeDown() }
            else { cards.swipeUp() }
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
