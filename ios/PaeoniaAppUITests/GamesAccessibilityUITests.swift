import XCTest

/// Exercises native alternatives without using board coordinates or drag gestures.
final class GamesAccessibilityUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testFourInARowCanDropUsingANativeButton() {
        let app = launch("connect-four-your-turn")
        app.buttons["games.board.controls"].tap()
        let drop = app.buttons["connectFour.drop.0"]
        XCTAssertTrue(drop.waitForExistence(timeout: 5))
        XCTAssertTrue(drop.isEnabled)
        drop.tap()
        // The same move path hands over the turn, disabling another drop.
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: drop)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
    }

    /// The board fills most of the screen at the largest text size, and the turn is below it.
    @MainActor
    func testScrollingPastTheBoardAtAX5NeverDropsADisc() {
        let app = launch("connect-four-your-turn", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let column = app.descendants(matching: .any)["connectFour.column.0"].firstMatch
        XCTAssertTrue(column.waitForExistence(timeout: 20))
        let before = column.value as? String
        let top = column.frame.minY
        column.swipeUp()
        XCTAssertLessThan(column.frame.minY, top - 40, "A swipe that starts on the board scrolls the screen")
        XCTAssertEqual(column.value as? String, before)

        column.tap()
        let dropped = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", before ?? ""), object: column)
        XCTAssertEqual(XCTWaiter.wait(for: [dropped], timeout: 5), .completed, "A tap still drops")
    }

    @MainActor
    func testMapCoordinatesSelectInBothAuthorAndGuessing() {
        for scenario in ["guess-my-spot-check-missing", "guess-my-spot-guess"] {
            let app = launch(scenario)
            let confirm = app.buttons[scenario == "guess-my-spot-guess"
                ? "guessMySpot.guess.lock" : "guessMySpot.check.send"]
            XCTAssertFalse(confirm.isEnabled)
            let choose = app.buttons["guessMySpot.choosePlace"]
            XCTAssertTrue(choose.waitForExistence(timeout: 5))
            choose.tap()
            let latitude = app.textFields["guessMySpot.place.latitude"]
            let longitude = app.textFields["guessMySpot.place.longitude"]
            XCTAssertTrue(latitude.waitForExistence(timeout: 5))
            latitude.tap()
            latitude.typeText("-33.86")
            longitude.tap()
            longitude.typeText("151.21\n")
            let select = app.buttons["guessMySpot.place.select"]
            if !select.isHittable { app.swipeUp() }
            XCTAssertTrue(select.isEnabled)
            select.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertTrue(confirm.isEnabled)
            app.terminate()
        }
    }

    @MainActor
    func testLudoExposesNativeRollAndAllPawnState() {
        let app = launch("ludo-your-turn")
        let controls = app.buttons["games.board.controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 20))
        controls.tap()
        let roll = app.buttons["ludo.roll"]
        XCTAssertTrue(roll.waitForExistence(timeout: 5))
        // Both partners' pawns in base must remain inspectable before they can move.
        for player in 1...2 {
            for pawn in 0..<2 {
                XCTAssertTrue(app.staticTexts["ludo.pawn.state.\(player).\(pawn)"].exists)
            }
        }
        roll.tap()
        XCTAssertFalse(roll.exists)
    }

    @MainActor
    private func launch(_ scenario: String, textSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-paeonia-scenario", scenario, "-paeonia-scenario-hide-controls", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchWithExtraAccessibilityTools()
        let next = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where next.waitForExistence(timeout: 1) { next.tap() }
        return app
    }
}
