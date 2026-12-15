import XCTest

extension EncryptionJourneyUITests {
    func testAnExpectedSignOutExplainsThePauseBeforeAskingForCodes() {
        let app = launch("renew", norwegian: true, compact: true)
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        tap("rotation.later", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"])
        capture(app, "reconnect-nb")
        chooseHowToCheck(in: app, norwegian: true)
        capture(app, "choose-nb")
        checkDisclosure("verify.later", detail: "verify.later.detail", in: app)
        tap("verify.show", in: app)
        visible("code.shown", in: app)
        XCTAssertFalse(item("code.field", in: app).exists)
        tap("verify.show", in: app)
        XCTAssertTrue(item("code.shown", in: app).waitForNonExistence(timeout: 3))
        tap("verify.reason", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"])
    }

    func testAnUnexpectedPartnerChangeNeverAssumesWhatTheyDid() {
        let app = launch("changed-key")
        checkIntroduction(in: app, reason: "partner", words: ["partner", "new code", "ask"])
        capture(app, "reconnect-partner-en")
        checkDisclosure("verify.whyChanged", detail: "verify.whyChanged.detail", in: app)
        chooseHowToCheck(in: app)
        capture(app, "choose-en")
        tap("verify.next", in: app)
        visible("verify.check", in: app)
        checkStep(2, in: app)
        XCTAssertTrue(item("change", in: app).exists)
        XCTAssertFalse(item("verify.check", in: app).isEnabled)
        XCTAssertFalse(item("code.shown", in: app).exists)
    }

    func testAnUnfinishedCheckDoesNotDisplayCodesUntilAsked() {
        let app = launch("awaiting", norwegian: true)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("progress", in: app).exists)
        capture(app, "awaiting-nb")
        tap("awaiting.show", in: app)
        visible("code.shown", in: app)
        visible("pairQR.show", in: app)
        XCTAssertFalse(item("verify.check", in: app).exists)
    }

    func checkIntroduction(
        in app: XCUIApplication, reason: String, words: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        visible("verify.continue", in: app, file: file, line: line)
        let element = item("verify.intro." + reason, in: app)
        XCTAssertTrue(element.exists, file: file, line: line)
        // A transient iCloud-save banner can still be visible above this step.
        let labels = element.descendants(matching: .staticText).allElementsBoundByIndex.map(\.label)
        let copy = labels.joined(separator: " ").lowercased()
        for word in words {
            XCTAssertTrue(copy.contains(word), "Missing \(word) in \(copy)", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(copy.split(whereSeparator: \.isWhitespace).count, 34, copy, file: file, line: line)
        for id in ["code.shown", "code.field", "pairQR.scan", "verify.next", "rotation.review", "progress"] {
            XCTAssertFalse(item(id, in: app).exists, id, file: file, line: line)
        }
    }

    func chooseHowToCheck(
        in app: XCUIApplication, norwegian: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        tap("verify.continue", in: app, file: file, line: line)
        visible("verify.next", in: app, file: file, line: line)
        checkStep(1, in: app, norwegian: norwegian, file: file, line: line)
        XCTAssertTrue(item("verify.show", in: app).exists, file: file, line: line)
        XCTAssertFalse(item("code.shown", in: app).exists, file: file, line: line)
        XCTAssertFalse(item("code.field", in: app).exists, file: file, line: line)
    }
}
