import XCTest

extension EncryptionJourneyUITests {
    func testSetupCanGoBackBeforeTurningOnEncryption() {
        let app = launch("setup", norwegian: true)
        tap("setup.next", in: app)
        visible("setup.create", in: app)
        checkStep(2, in: app, norwegian: true)
        capture(app, "setup-key-nb")
        tap("setup.back", in: app)
        visible("setup.privacy", in: app)
        visible("signOut", in: app)
        checkStep(1, in: app, norwegian: true)
        XCTAssertFalse(item("setup.create", in: app).exists)
        tap("setup.next", in: app)
        tap("setup.create", in: app)
        visible("waiting.refresh", in: app)
        checkRefreshContext("waiting.refresh", includes: "partneren din åpne Paeonia", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
    }

    func checkRefreshContext(
        _ id: String, includes subject: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let value = item(id, in: app).value as? String ?? ""
        XCTAssertTrue(
            value.localizedCaseInsensitiveContains(subject), "Missing subject on \(id)", file: file, line: line
        )
        for progress in ["Step ", "Steg ", "%"] {
            XCTAssertFalse(value.contains(progress), file: file, line: line)
        }
    }

    func testRecoveryWithoutAPartnerCanReturnFromResetAndRetry() {
        let app = launch("recovery-solo")
        tap("recovery.otherWays", in: app)
        visible("recovery.device", in: app)
        checkStep(1, in: app)
        XCTAssertFalse(item("recovery.partner", in: app).exists)
        tap("startOver", in: app)
        visible("startOver.review", in: app)
        checkStep(2, in: app)
        XCTAssertFalse(item("startOver.confirm", in: app).exists)
        capture(app, "reset-review-en")
        tap("recovery.back", in: app)
        visible("recovery.device", in: app)
        tap("recovery.back", in: app)
        visible("signOut", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        tap("recovery.refresh", in: app)
        visible("settings.status", in: app)
    }
}
