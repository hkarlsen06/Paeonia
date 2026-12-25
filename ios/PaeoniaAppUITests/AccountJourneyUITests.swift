import XCTest

/// Leaving a partner and then deleting the account, run through the real root in the paired
/// local flow. Each one ends what was open and lands on the screen the person should see next.
/// `PaeoniaAppUITests` signs out at the end of its first journey.
final class AccountJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLeavingThePartnerThenDeletingTheAccountStartsOver() throws {
        let app = openProfileInPairedApp()

        confirm(app, row: "settings.account.leave", button: "settings.account.leave.confirm")
        XCTAssertTrue(app.buttons["pairing.share"].waitForExistence(timeout: 10))
        assertNoMainTabs(in: app)

        // Without a partner, the account links are at the bottom of the invite screen.
        confirm(app, row: "account.footer.delete", button: "settings.account.delete.confirm")
        XCTAssertTrue(app.buttons["welcome.start"].waitForExistence(timeout: 10))
        assertNoMainTabs(in: app)
    }

    @MainActor
    private func assertNoMainTabs(in app: XCUIApplication) {
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        let mainTab = NSPredicate(format: "identifier BEGINSWITH %@", "mainTab.")
        XCTAssertFalse(app.buttons.matching(mainTab).firstMatch.exists)
    }

    @MainActor
    private func openProfileInPairedApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        // English, so the headlines can be checked.
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let settingsTab = app.mainTabButton(.settings)
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10))
        settingsTab.tap()

        let profileRow = app.buttons["settings.profile"]
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5))
        profileRow.tap()
        return app
    }

    /// The account rows sit below the fold, so swipe until the row shows.
    @MainActor
    private func confirm(_ app: XCUIApplication, row: String, button: String) {
        let rowButton = app.buttons[row]
        for _ in 0..<6 where !(rowButton.exists && rowButton.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(rowButton.waitForExistence(timeout: 5))
        rowButton.tap()

        // An alert action shows as a button inside a button with the same identifier.
        let confirmButton = app.alerts.buttons.matching(identifier: button).firstMatch
        XCTAssertTrue(confirmButton.waitForExistence(timeout: 5))
        confirmButton.tap()
    }
}
