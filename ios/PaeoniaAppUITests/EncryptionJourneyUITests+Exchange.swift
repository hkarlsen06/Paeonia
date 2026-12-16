import XCTest

extension EncryptionJourneyUITests {
    func testInviterChecksTheSameCodeThePartnerReadsWithoutTyping() {
        let app = launch("verify", norwegian: true)
        checkIntroduction(in: app, reason: "paired", words: ["invitasjon", "riktig person"], norwegian: true)
        capture(app, "connected-nb")
        tap("verify.call", in: app)
        let shared = checkComparisonCode(in: app, norwegian: true)
        XCTAssertTrue(item("verify.check", in: app).isEnabled)
        XCTAssertFalse(item("awaiting.show", in: app).exists)
        capture(app, "compare-call-nb")
        tap("verify.check", in: app)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("pairQR.image", in: app).exists)
        tap("awaiting.show", in: app)
        visible("pairQR.image", in: app)
        XCTAssertEqual(item("code.shown", in: app).value as? String, shared)
        XCTAssertFalse(item("progress", in: app).exists)
        XCTAssertFalse(item("verify.check", in: app).exists)
        XCTAssertFalse(item("settings.status", in: app).exists)

        let partner = launch("partner")
        checkIntroduction(in: partner, reason: "paired", words: ["invite", "right person"], showsQR: true)
        capture(partner, "partner-intro-en")
        tap("pairQR.show", in: partner)
        visible("pairQR.image", in: partner)
        XCTAssertFalse(item("pairQR.image", in: partner).label.isEmpty)
        checkStep(2, in: partner)
        XCTAssertFalse(item("verify.check", in: partner).exists)
        capture(partner, "partner-qr-en")
        tap("verify.back", in: partner)
        checkIntroduction(in: partner, reason: "paired", words: ["invite", "right person"], showsQR: true)
        tap("verify.call", in: partner)
        XCTAssertEqual(checkComparisonCode(in: partner), shared)
        visible("verify.reading", in: partner)
        XCTAssertFalse(item("verify.reading", in: partner).label.isEmpty)
        XCTAssertFalse(item("verify.check", in: partner).exists)
        XCTAssertFalse(item("settings.status", in: partner).exists)
        capture(partner, "partner-reading-en")
    }

    @discardableResult
    func checkComparisonCode(
        in app: XCUIApplication, norwegian: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) -> String {
        visible("code.shown", in: app, file: file, line: line)
        checkStep(2, in: app, norwegian: norwegian, file: file, line: line)
        XCTAssertFalse(item("code.field", in: app).exists, file: file, line: line)
        let shown = item("code.shown", in: app)
        XCTAssertFalse(shown.label.isEmpty, file: file, line: line)
        let readout = shown.value as? String ?? ""
        let groups = readout.split(whereSeparator: \.isWhitespace)
        XCTAssertEqual(groups.count, 16, file: file, line: line)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 && $0.allSatisfy(\.isHexDigit) }, file: file, line: line)
        XCTAssertEqual(readout, readout.uppercased(), file: file, line: line)
        return readout
    }

    func testPartnerCanApproveEarlierHistoryWithoutNewPairCheck() {
        let app = launch("approve-history")
        tap("request.open", in: app)
        visible("request.history.key", in: app)
        checkStep(1, in: app)
        capture(app, "approve-history-en")
        tap("request.next", in: app)
        visible("code.field", in: app)
        checkStep(2, in: app)
        tap("code.field", in: app)
        item("code.field", in: app).typeText("67EFE22ABE730C5BCB09D56C6221CA6F\n")
        XCTAssertTrue(item("request.approve", in: app).isEnabled)
        tap("request.approve", in: app)
        XCTAssertTrue(item("request.approve", in: app).waitForNonExistence(timeout: 5))
        visible("settings.status", in: app)
        XCTAssertFalse(item("request.open", in: app).exists)
        XCTAssertFalse(item("verify.call", in: app).exists)
    }
}
