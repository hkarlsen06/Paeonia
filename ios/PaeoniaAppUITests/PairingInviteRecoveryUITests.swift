import XCTest

final class PairingInviteRecoveryUITests: XCTestCase {
    @MainActor
    func testIncompleteLinkOpensEmptyEntryAndWaitsForThePartnerCode() {
        let app = launch("local-flow-fresh")
        let invalid = app.staticTexts["pairing.codeEntry.invalid"]
        XCTAssertTrue(invalid.waitForExistence(timeout: 12))
        XCTAssertTrue(invalid.label.contains("Ask for a new one"))
        let submit = app.buttons["pairing.codeEntry.submit"]
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(app.buttons["welcome.signIn.changeCode"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("02BCDE")
        let saved = app.buttons["welcome.signIn.changeCode"]
        XCTAssertFalse(invalid.exists)
        XCTAssertFalse(saved.exists)
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let field = app.textFields["pairing.codeEntry.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "02BCDE")
    }

    @MainActor
    func testPairedAccountGetsThePairedNoticeInsteadOfEntry() {
        let app = launch("local-flow-paired")
        XCTAssertTrue(app.staticTexts["You're already paired"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["pairing.codeEntry.submit"].exists)
    }

    /// A real app URL launch exercises the operating system's delivery of
    /// the fragment. Only a synthetic token is allowed in a UI test log.
    @MainActor
    func testOpeningThePrivateLinkKeepsItsFragment() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        app.launchArguments = ["-paeonia-scenario-hide-controls", "YES", "-paeonia-test-invite-delivery", "YES"]
        app.open(try Self.syntheticURL())
        let saved = app.buttons["welcome.signIn.changeCode"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["pairing.codeEntry.invalid"].exists)
        XCTAssertFalse(app.buttons["pairing.join.accept"].exists)
        saved.tap()
        let field = app.textFields["pairing.codeEntry.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "01ABCD")
    }

    static func syntheticURL() throws -> URL {
        let expiry = UInt64(Date.now.addingTimeInterval(7 * 86_400).timeIntervalSince1970)
        var data = Data(repeating: 0x66, count: 16)
        data.append(withUnsafeBytes(of: expiry.bigEndian) { Data($0) })
        data.append(Data(repeating: 0xAC, count: 64))
        let token = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try XCTUnwrap(URL(string: "paeonia://connect/01ABCD#pi1.\(token)"))
    }

    @MainActor
    private func launch(_ scenario: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        // Only the public part of a synthetic invitation survived the handoff.
        app.launchEnvironment["PAEONIA_LAUNCH_LINK"] = "paeonia://connect/01ABCD"
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments += ["-paeonia-scenario-hide-controls", "YES"]
        app.launch()
        return app
    }
}
