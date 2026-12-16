import XCTest

extension EncryptionJourneyUITests {
    func testAnExpectedSignOutExplainsThePauseBeforeAskingForCodes() {
        let app = launch("renew", norwegian: true, compact: true)
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        tap("rotation.later", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"], norwegian: true)
        capture(app, "reconnect-nb")
        checkDisclosure("verify.later", detail: "verify.later.detail", in: app)
        revealFully(item("verify.call", in: app), in: app)
        tap("verify.call", in: app)
        checkComparisonCode(in: app, norwegian: true)
        capture(app, "reconnect-call-nb")
        tap("verify.back", in: app)
        XCTAssertTrue(item("code.shown", in: app).waitForNonExistence(timeout: 3))
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"], norwegian: true)
    }

    func testAnUnexpectedPartnerChangeNeverAssumesWhatTheyDid() {
        let app = launch("changed-key")
        checkIntroduction(in: app, reason: "partner", words: ["partner", "new code", "ask"])
        capture(app, "reconnect-partner-en")
        checkDisclosure("verify.whyChanged", detail: "verify.whyChanged.detail", in: app)
        revealFully(item("verify.call", in: app), in: app)
        tap("verify.call", in: app)
        checkComparisonCode(in: app)
        visible("verify.check", in: app)
        XCTAssertTrue(item("change", in: app).exists)
        XCTAssertFalse(item("settings.status", in: app).exists)
        capture(app, "reconnect-call-en")
    }

    func testAnUnfinishedCheckDoesNotDisplayCodesUntilAsked() {
        let app = launch("awaiting", norwegian: true)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("pairQR.image", in: app).exists)
        XCTAssertFalse(item("progress", in: app).exists)
        capture(app, "awaiting-nb")
        tap("awaiting.show", in: app)
        visible("code.shown", in: app)
        visible("pairQR.image", in: app)
        XCTAssertFalse(item("verify.check", in: app).exists)
        capture(app, "awaiting-codes-nb")
        tap("awaiting.show", in: app)
        XCTAssertTrue(item("pairQR.image", in: app).waitForNonExistence(timeout: 3))
        XCTAssertFalse(item("code.shown", in: app).exists)
    }

    func checkIntroduction(
        in app: XCUIApplication, reason: String, words: [String], norwegian: Bool = false, showsQR: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        visible("verify.call", in: app, file: file, line: line)
        checkStep(1, in: app, norwegian: norwegian, file: file, line: line)
        let element = item("verify.intro." + reason, in: app)
        XCTAssertTrue(element.exists, file: file, line: line)
        // A transient iCloud-save banner can still be visible above this step.
        let labels = element.descendants(matching: .staticText).allElementsBoundByIndex.map(\.label)
        let copy = labels.joined(separator: " ").lowercased()
        for word in words {
            XCTAssertTrue(copy.contains(word), "Missing \(word) in \(copy)", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(copy.split(whereSeparator: \.isWhitespace).count, 34, copy, file: file, line: line)
        let qr = showsQR ? "pairQR.show" : "pairQR.scan"
        let other = showsQR ? "pairQR.scan" : "pairQR.show"
        for id in [qr, "verify.call"] {
            let action = item(id, in: app)
            XCTAssertTrue(action.exists, id, file: file, line: line)
            XCTAssertFalse(action.label.isEmpty, id, file: file, line: line)
        }
        for id in [other, "code.shown", "code.field", "pairQR.image", "verify.check", "rotation.review"] {
            XCTAssertFalse(item(id, in: app).exists, id, file: file, line: line)
        }
    }
}
