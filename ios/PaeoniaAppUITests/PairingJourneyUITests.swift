import XCTest

/// Pairing with a typed code, from the invite screen to the partner check. The person's own
/// invitation never puts its secret in accessibility output, one group opens nothing, the full
/// code waits for consent, and the check comes after the celebration and before the app.
@MainActor
final class PairingJourneyUITests: XCTestCase {
    func testTypingAPartnersCodeWaitsForConsentThenCelebratesBeforeTheCheck() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-pairing"
        app.launchArguments = [
            "-paeonia-scenario-hide-controls", "YES", "-sounds.app.isOn", "NO", "-paeonia-scenario-invite-qr",
            "-paeonia-scenario-typed-code", "-paeonia-scenario-pending-check",
        ]
        app.launch()

        let qr = app.images["pairing.invite.qr.image"]
        XCTAssertTrue(qr.waitForExistence(timeout: 10))
        XCTAssertFalse(qr.label.contains("#pi1."))
        XCTAssertFalse((qr.value as? String)?.contains("#pi1.") == true)
        XCTAssertTrue(app.buttons["pairing.share"].isEnabled)
        capture(app, "Private invitation")

        app.buttons["pairing.enterCode"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let field = app.descendants(matching: .any)["pairing.codeEntry.field"]
        let submit = app.buttons["pairing.codeEntry.submit"]
        let join = app.buttons["pairing.join.accept"]
        app.typeText("02BCDE")
        XCTAssertEqual(field.value as? String, "02BCDE")
        app.typeText("3W7")
        XCTAssertFalse((field.value as? String ?? "3W7").contains("3W7"))
        XCTAssertFalse(submit.isEnabled)
        // A full code lights up but waits for Continue, so a typo can be fixed.
        app.typeText("A9F")
        XCTAssertFalse(join.waitForExistence(timeout: 2))
        XCTAssertTrue(submit.isEnabled)
        submit.tap()

        XCTAssertTrue(join.waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.buttons["pairingCelebration.continue"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(try app.snapshot().containsTypedInviteSecret)
        capture(app, "Consent before joining")
        join.tap()

        finishCelebration(in: app)
        XCTAssertTrue(app.buttons["encryption.pairQR.show"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture(app, "Partner check")
    }

    private func finishCelebration(in app: XCUIApplication) {
        let check = app.buttons["encryption.verify.call"]
        if !UIAccessibility.isReduceMotionEnabled {
            let intro = app.buttons["pairingCelebration.intro"]
            XCTAssertTrue(intro.waitForExistence(timeout: 12))
            XCTAssertFalse(check.exists)
            intro.tap()
        }
        let action = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(action.waitForExistence(timeout: 12))
        XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(check.exists)
        action.tap()
        XCTAssertTrue(check.waitForExistence(timeout: 5))
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElementSnapshot {
    var containsTypedInviteSecret: Bool {
        let text = (label + (value as? String ?? "") + identifier).filter { $0.isLetter || $0.isNumber }
        return text.uppercased().contains("3W7A9F") || children.contains { $0.containsTypedInviteSecret }
    }
}
