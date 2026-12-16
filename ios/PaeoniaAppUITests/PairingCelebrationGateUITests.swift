import XCTest

@MainActor
final class PairingCelebrationGateUITests: XCTestCase {
    func testJoiningWithACodeCanSkipTheIntroThenContinueToTheCheck() {
        let app = launch("local-flow-pairing")
        let enter = app.buttons["pairing.enterCode"]
        XCTAssertTrue(enter.waitForExistence(timeout: 10))
        enter.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("02BCDE")
        let join = app.buttons["pairing.join.accept"]
        XCTAssertFalse(join.exists)
        app.buttons["pairing.codeEntry.submit"].tap()
        XCTAssertTrue(join.waitForExistence(timeout: 8))
        join.tap()

        finishCelebration(in: app, skipIntro: true)
        XCTAssertTrue(app.buttons["encryption.pairQR.show"].waitForExistence(timeout: 5))
    }

    func testInviterReturningToANewPairingGetsTheWholeCelebrationBeforeTheCheck() {
        let app = launch("local-flow-paired")
        finishCelebration(in: app, skipIntro: false)
        XCTAssertTrue(app.buttons["encryption.pairQR.scan"].waitForExistence(timeout: 5))
    }

    private func launch(_ scenario: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        app.launchArguments = [
            "-paeonia-scenario-hide-controls", "YES", "-sounds.app.isOn", "NO", "-paeonia-scenario-pending-check"
        ]
        app.launch()
        return app
    }

    private func finishCelebration(in app: XCUIApplication, skipIntro: Bool) {
        let intro = app.buttons["pairingCelebration.intro"]
        let check = app.buttons["encryption.verify.call"]
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertTrue(intro.waitForExistence(timeout: 10))
            XCTAssertFalse(check.exists)
            if skipIntro { intro.tap() }
        }

        let action = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(action.waitForExistence(timeout: 12))
        XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        let connection = app.descendants(matching: .any)["pairingCelebration.connection"]
        XCTAssertTrue(connection.exists)
        XCTAssertFalse(connection.label.contains("Robin"))
        XCTAssertFalse(check.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        action.tap()

        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertFalse(intro.exists)
        XCTAssertFalse(connection.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }
}
