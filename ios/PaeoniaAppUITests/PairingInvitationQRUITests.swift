import XCTest

@MainActor
final class PairingInvitationQRUITests: XCTestCase {
    func testInvitationShowsQRAndScanningStopsAtConsent() {
        for language in ["en", "nb"] {
            let app = launch(simulateScan: true, language: language)
            defer { app.terminate() }
            checkInvitationLayout(in: app, language: language)
            app.buttons["pairing.invite.scanQR"].tap()
            assertWaitingForConsent(app)
        }
    }

    private func checkInvitationLayout(in app: XCUIApplication, language: String) {
        let image = app.images["pairing.invite.qr.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        XCTAssertFalse(image.label.contains("#pi1."))
        XCTAssertFalse((image.value as? String)?.contains("#pi1.") == true)
        let code = invitationGroups(in: app)
        XCTAssertTrue(app.buttons["pairing.invite.copy"].exists)
        XCTAssertTrue(app.buttons["pairing.invite.newCode"].exists)
        XCTAssertTrue(app.buttons["pairing.share"].isEnabled)
        capture(app, "Private invitation " + language)
        XCTAssertTrue(app.frame.contains(image.frame))
        XCTAssertGreaterThan(image.frame.height, code.frame.height)
        XCTAssertLessThanOrEqual(image.frame.maxX, code.frame.minX)
        XCTAssertTrue(image.frame.minY < code.frame.midY && code.frame.midY < image.frame.maxY)
        XCTAssertTrue(app.frame.contains(code.frame))
        XCTAssertTrue(app.buttons["pairing.invite.copy"].isHittable)
        XCTAssertTrue(app.buttons["pairing.invite.newCode"].isHittable)
        XCTAssertTrue(app.buttons["pairing.invite.scanQR"].isHittable)
        XCTAssertTrue(app.buttons["pairing.enterCode"].isHittable)
        XCTAssertLessThanOrEqual(image.frame.maxY, app.buttons["pairing.share"].frame.minY)
    }

    private func invitationGroups(in app: XCUIApplication) -> XCUIElement {
        let code = app.descendants(matching: .any)["pairing.invite.code"]
        XCTAssertTrue(code.exists)
        // Only the local scenario displays these two synthetic groups.
        XCTAssertTrue(code.value as? String == "J4B8FT 9V2WAN")
        XCTAssertFalse(code.frame.intersects(app.buttons["pairing.invite.copy"].frame))
        XCTAssertFalse(code.frame.intersects(app.buttons["pairing.invite.newCode"].frame))
        return code
    }

    func testPrivateInvitationAndScannerStayReachableAtAX5() throws {
        try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        for language in ["en", "nb"] {
            let app = launch(simulateScan: true, language: language)
            defer { app.terminate() }
            let qr = app.images["pairing.invite.qr.image"]
            XCTAssertTrue(qr.waitForExistence(timeout: 10))
            let code = invitationGroups(in: app)
            XCTAssertLessThanOrEqual(qr.frame.maxY, code.frame.minY)
            XCTAssertGreaterThan(qr.frame.height, code.frame.height)
            XCTAssertTrue(app.frame.contains(qr.frame))
            capture(app, "Invitation at AX5 " + language)
            if !app.frame.contains(code.frame) {
                for _ in 0..<4 where !app.frame.contains(code.frame) { app.swipeUp(velocity: .slow) }
                XCTAssertTrue(app.frame.contains(code.frame))
                capture(app, "Two groups at AX5 " + language)
            }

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

    func testTypingBothGroupsOpensOnePreviewAndWaitsForJoin() throws {
        try checkTypedInvitation(textSize: "standard")
    }

    func testTypingBothGroupsOpensOnePreviewAndWaitsForJoinAtAX5() throws {
        try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        try checkTypedInvitation(textSize: "AX5")
    }

    private func checkTypedInvitation(textSize: String) throws {
        for language in ["en", "nb"] {
            let app = launch(simulateScan: true, language: language, typed: true)
            defer { app.terminate() }
            let enter = app.buttons["pairing.enterCode"]
            XCTAssertTrue(enter.waitForExistence(timeout: 10))
            for _ in 0..<6 where !enter.isHittable { app.swipeUp() }
            enter.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

            let field = app.descendants(matching: .any)["pairing.codeEntry.field"]
            let submit = app.buttons["pairing.codeEntry.submit"]
            app.typeText("02BCDE")
            XCTAssertEqual(field.value as? String, "02BCDE")
            XCTAssertTrue(submit.isEnabled)
            XCTAssertFalse(app.buttons["pairing.join.accept"].exists)
            capture(app, "First group " + textSize + " " + language)

            app.typeText("3W7")
            XCTAssertFalse((field.value as? String ?? "3W7").contains("3W7"))
            XCTAssertFalse(submit.isEnabled)
            capture(app, "Second group " + textSize + " " + language)
            app.typeText("A9F")
            // A full code lights up but waits for Continue, so a typo can be fixed.
            XCTAssertFalse(app.buttons["pairing.join.accept"].waitForExistence(timeout: 2))
            XCTAssertTrue(field.exists)
            XCTAssertTrue(submit.isEnabled)
            capture(app, "Full code " + textSize + " " + language)
            submit.tap()

            assertWaitingForConsent(app)
            XCTAssertFalse(field.exists)
            XCTAssertFalse(try app.snapshot().containsTypedInviteSecret)
            joinAndCheckCelebration(in: app)
        }
    }

    private func joinAndCheckCelebration(in app: XCUIApplication) {
        let join = app.buttons["pairing.join.accept"]
        for _ in 0..<6 where !join.isHittable { app.swipeUp() }
        join.tap()
        let next = UIAccessibility.isReduceMotionEnabled ? "pairingCelebration.continue" : "pairingCelebration.intro"
        XCTAssertTrue(app.buttons[next].waitForExistence(timeout: 12))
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
        XCTAssertFalse(app.buttons["pairing.join.accept"].exists)
        app.buttons["pairing.codeEntry.submit"].tap()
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
        XCTAssertEqual(app.buttons.matching(identifier: "pairing.join.accept").count, 1)
        XCTAssertTrue(join.isEnabled)
        XCTAssertFalse(app.buttons["pairingCelebration.intro"].exists)
        XCTAssertFalse(app.buttons["pairingCelebration.continue"].exists)
        XCTAssertFalse(app.buttons["encryption.pairQR.scan"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    private func launch(
        _ scenario: String = "local-flow-pairing", simulateScan: Bool, language: String? = nil, typed: Bool = false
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
        if typed { app.launchArguments.append("-paeonia-scenario-typed-code") }
        app.launch()
        return app
    }
}

private extension XCUIElementSnapshot {
    var containsTypedInviteSecret: Bool {
        let text = (label + (value as? String ?? "") + identifier).filter { $0.isLetter || $0.isNumber }
        return text.uppercased().contains("3W7A9F") || children.contains { $0.containsTypedInviteSecret }
    }
}
