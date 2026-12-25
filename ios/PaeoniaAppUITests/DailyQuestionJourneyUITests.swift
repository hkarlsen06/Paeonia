import XCTest

/// Answering a daily question the partner already answered, through the real root in the
/// paired local flow. Their answer stays hidden until this person answers. Then the cover turns
/// into the question's chat, and closing it goes back to the screen that opened it.
final class DailyQuestionJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAnsweringOpensTheChatInTheCoverAndClosingReturnsHome() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launch()

        // With five tabs the system tab bar drops the tabs' accessibility identifiers, so
        // the Us tab is found by its place: the first of us, questions, games, memories, settings.
        let usTab = app.tabBars.firstMatch.buttons.element(boundBy: 0)
        XCTAssertTrue(usTab.waitForExistence(timeout: 10))
        XCTAssertTrue(usTab.isSelected)

        // The local flow's partner answered yesterday's question, so it waits on the Home
        // card as a locked row.
        let lockedRow = app.buttons.matching(identifier: "daily.lockedRow").firstMatch
        XCTAssertTrue(lockedRow.waitForExistence(timeout: 10))
        let unrevealedAnswer = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "started pouring"))
            .firstMatch
        XCTAssertFalse(unrevealedAnswer.exists, "A locked answer must not appear in accessibility output")
        lockedRow.tap()

        let answerField = app.descendants(matching: .any)["daily.answer.text"]
        let fieldExists = answerField.waitForExistence(timeout: 5)
        capture(app, named: "Daily answer composer")
        XCTAssertTrue(fieldExists, app.debugDescription)
        answerField.tap()
        answerField.typeText("The lake walk")
        waitForKeyboard(app)
        capture(app, named: "Daily answer with keyboard")

        let send = app.buttons["daily.flow.primary"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()

        // The cover turns into the question's chat, with the partner's answer and the composer.
        XCTAssertTrue(app.descendants(matching: .any)["chat.composer.field"].waitForExistence(timeout: 10))
        let partnerAnswer = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "started pouring"))
            .firstMatch
        XCTAssertTrue(partnerAnswer.waitForExistence(timeout: 5))

        let close = app.buttons["daily.chat.close"]
        XCTAssertTrue(close.exists)
        close.tap()

        // Closing lands back on the Us tab, where the row was tapped, not on the Questions tab.
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(usTab.waitForExistence(timeout: 5))
        XCTAssertTrue(usTab.isSelected)
    }

    /// Typing can finish before the keyboard is on screen. It would then rise over Send
    /// between finding the button and tapping it.
    @MainActor
    private func waitForKeyboard(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        let isUp = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in keyboard.exists && keyboard.frame.maxY <= app.frame.maxY },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [isUp], timeout: 10), .completed, "The keyboard never came up")
    }

    @MainActor
    private func capture(_ app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
