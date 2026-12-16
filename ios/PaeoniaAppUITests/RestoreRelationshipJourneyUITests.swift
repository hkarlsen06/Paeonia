import XCTest

/// A former partner used the invite and asked to bring back what the two had. The
/// inviter answers through the real root in a local flow. Bringing it back plays the
/// reunion celebration and lands in the paired app. Starting fresh makes a new couple,
/// which gets the first pairing celebration even though this phone celebrated the
/// old couple.
final class RestoreRelationshipJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testBringingItBackCelebratesTheReunionThenOpensThePairedAppWithoutTheFirstDay() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-restore-request"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-sounds.app.isOn", "NO"]
        app.launch()

        let bringBack = app.buttons["pairing.restore.request.bringBack"]
        XCTAssertTrue(bringBack.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Robin wants to bring back what you had"].exists)
        XCTAssertFalse(app.buttons["pairing.share"].exists)

        bringBack.tap()

        // The couple came back: the celebration plays once more, as a reunion.
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertTrue(app.buttons["pairingCelebration.intro"].waitForExistence(timeout: 8))
        }
        let pickUp = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(pickUp.waitForExistence(timeout: 10))
        XCTAssertFalse(bringBack.exists)
        // The button reserves its place before its title appears.
        XCTAssertTrue(pickUp.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        XCTAssertFalse(app.buttons["pairingCelebration.intro"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["pairingCelebration.connection"].exists)
        XCTAssertEqual(pickUp.label, "Continue")
        pickUp.tap()

        // No first day after it, only the tabs.
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(pickUp.exists)
    }

    @MainActor
    func testStartingFreshCelebratesTheNewCoupleAsAFirstPairing() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-restore-request"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-sounds.app.isOn", "NO"]
        app.launch()

        let startFresh = app.buttons["pairing.restore.request.startFresh"]
        XCTAssertTrue(startFresh.waitForExistence(timeout: 10))
        startFresh.tap()

        let confirmStartFresh = app.alerts.buttons.matching(identifier: "pairing.restore.startFresh.confirm").firstMatch
        XCTAssertTrue(confirmStartFresh.waitForExistence(timeout: 5))
        confirmStartFresh.tap()

        // A new couple: the first pairing celebration, not the reunion.
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertTrue(app.buttons["pairingCelebration.intro"].waitForExistence(timeout: 8))
        }
        let getStarted = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(getStarted.waitForExistence(timeout: 10))
        XCTAssertTrue(getStarted.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        XCTAssertFalse(app.buttons["pairingCelebration.intro"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["pairingCelebration.connection"].exists)
        XCTAssertEqual(getStarted.label, "Continue")
        getStarted.tap()

        // The local flow's first day has nothing to show the inviter, so it ends on the tabs.
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(getStarted.exists)
    }
}
