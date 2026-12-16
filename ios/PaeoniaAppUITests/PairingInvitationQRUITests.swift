import XCTest

@MainActor
final class PairingInvitationQRUITests: XCTestCase {
    func testInvitationShowsQRAndScanningStopsAtConsent() {
        let app = launch(simulateScan: true)
        let image = app.images["pairing.invite.qr.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        XCTAssertFalse(image.label.contains("#pi1."))
        XCTAssertFalse((image.value as? String)?.contains("#pi1.") == true)
        let code = app.descendants(matching: .any)["pairing.invite.code"]
        XCTAssertTrue(code.exists)
        XCTAssertTrue(app.buttons["pairing.invite.copy"].exists)
        XCTAssertTrue(app.buttons["pairing.invite.newCode"].exists)
        XCTAssertTrue(app.buttons["pairing.share"].isEnabled)
        capture(app, "Private invitation")
        XCTAssertTrue(app.frame.contains(image.frame))
        XCTAssertGreaterThan(image.frame.height, code.frame.height)
        XCTAssertLessThanOrEqual(image.frame.maxY, code.frame.minY)
        XCTAssertLessThanOrEqual(image.frame.maxY, app.buttons["pairing.share"].frame.minY)

        app.buttons["pairing.invite.scanQR"].tap()
        assertWaitingForConsent(app)
    }

    func testPrivateInvitationAndScannerStayReachableAtAX5() throws {
        try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        for language in ["en", "nb"] {
            let app = launch(simulateScan: true, language: language)
            let qr = app.images["pairing.invite.qr.image"]
            XCTAssertTrue(qr.waitForExistence(timeout: 10))
            let code = app.descendants(matching: .any)["pairing.invite.code"]
            XCTAssertTrue(code.exists)
            XCTAssertLessThanOrEqual(qr.frame.maxY, code.frame.minY)
            XCTAssertGreaterThan(qr.frame.height, code.frame.height)
            XCTAssertTrue(app.frame.contains(qr.frame))
            capture(app, "Invitation at AX5 " + language)

            let scan = app.buttons["pairing.invite.scanQR"]
            for _ in 0..<6 where !scan.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(scan.isHittable)
            XCTAssertFalse(scan.frame.intersects(app.buttons["pairing.enterCode"].frame))
            capture(app, "Scanner at AX5 " + language)
            scan.tap()
            assertWaitingForConsent(app)
        }
    }

    func testCameraUnavailableOpensTheUsualCodeEntryOnRequest() {
        let app = launch(simulateScan: false)
        let scan = app.buttons["pairing.invite.scanQR"]
        XCTAssertTrue(scan.waitForExistence(timeout: 10))
        XCTAssertFalse(app.images["pairing.invite.qr.image"].exists)
        scan.tap()
        XCTAssertTrue(app.staticTexts["pairing.invite.qr.problem"].waitForExistence(timeout: 5))
        app.buttons["pairing.invite.qr.enter"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("02BCDE")
        XCTAssertTrue(app.buttons["pairing.join.accept"].waitForExistence(timeout: 8))
    }

    func testScanningBeforeSignInSavesTheInvitationForLater() {
        let app = launch("local-flow-fresh", simulateScan: true)
        scanFromCodeEntry("welcome.invited", in: app)
        let change = app.buttons["welcome.signIn.changeCode"]
        XCTAssertTrue(change.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["pairing.join.accept"].exists)
        change.tap()
        let field = app.textFields["pairing.codeEntry.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "02BCDE")
    }

    func testScanningFromPaywallReachesConsentWithoutAPurchase() {
        let app = launch("local-flow-paywall", simulateScan: true)
        scanFromCodeEntry("paywall.haveInviteCode", in: app)
        assertWaitingForConsent(app)
        XCTAssertFalse(app.buttons["paywall.primaryAction"].exists)
    }

    private func scanFromCodeEntry(_ id: String, in app: XCUIApplication) {
        let enter = app.buttons[id]
        XCTAssertTrue(enter.waitForExistence(timeout: 10))
        enter.tap()
        let scan = app.buttons["pairing.codeEntry.scanQR"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        if id == "paywall.haveInviteCode" { capture(app, "Scan an invitation from the paywall") }
        scan.tap()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertWaitingForConsent(_ app: XCUIApplication) {
        let join = app.buttons["pairing.join.accept"]
        XCTAssertTrue(join.waitForExistence(timeout: 10))
        XCTAssertTrue(join.isEnabled)
        XCTAssertFalse(app.buttons["pairingCelebration.continue"].exists)
        XCTAssertFalse(app.buttons["encryption.pairQR.scan"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    private func launch(
        _ scenario: String = "local-flow-pairing", simulateScan: Bool, language: String? = nil
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        app.launchArguments = ["-paeonia-scenario-hide-controls", "YES", "-sounds.app.isOn", "NO"]
        if let language {
            app.launchArguments += ["-AppleLanguages", "(\(language))"]
            app.launchArguments += ["-AppleLocale", language == "nb" ? "nb_NO" : "en_US"]
        }
        if simulateScan { app.launchArguments.append("-paeonia-scenario-invite-qr") }
        app.launch()
        return app
    }
}
