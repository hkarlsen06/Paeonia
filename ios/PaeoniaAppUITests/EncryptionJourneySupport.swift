import XCTest

extension EncryptionJourneyUITests {
    func launch(_ scenario: String, norwegian: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "encryption-\(scenario)"
        app.launchArguments = ["-paeonia-scenario-hide-controls", "YES"]
        app.launchArguments += norwegian
            ? ["-AppleLanguages", "(nb)", "-AppleLocale", "nb_NO"]
            : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    func item(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "encryption.\(id)").firstMatch
    }

    func visible(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(item(id, in: app).waitForExistence(timeout: 8), "Missing \(id)", file: file, line: line)
    }

    func tap(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let target = item(id, in: app)
        _ = target.waitForExistence(timeout: 2)
        for _ in 0..<5 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, "Unreachable \(id)", file: file, line: line)
        target.tap()
    }

    func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "privacy-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }

    func checkDisclosure(
        _ id: String, detail: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let body = item(detail, in: app)
        XCTAssertFalse(body.exists, file: file, line: line)
        tap(id, in: app, file: file, line: line)
        XCTAssertTrue(body.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertFalse(body.label.isEmpty, file: file, line: line)
        tap(id, in: app, file: file, line: line)
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), file: file, line: line)
    }
}

extension EncryptionJourneyUITests {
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

    func checkSaveContext(
        in app: XCUIApplication, norwegian: Bool = false, retry: Bool = false, resumed: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let action = item("rotation.save", in: app)
        let explanation = item(retry ? "rotation.retry" : "rotation.consequences", in: app)
        XCTAssertTrue(explanation.waitForExistence(timeout: 3), file: file, line: line)
        let value = action.value as? String ?? ""
        let step = norwegian ? "Steg 2 av 2" : "Step 2 of 2"
        XCTAssertFalse(explanation.label.isEmpty, file: file, line: line)
        XCTAssertTrue(value.contains(explanation.label), "Missing save context", file: file, line: line)
        XCTAssertEqual(value.contains(step), !resumed, file: file, line: line)
        XCTAssertFalse(value.contains("%"), file: file, line: line)
    }

    func checkStep(
        _ step: Int, in app: XCUIApplication, norwegian: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let progress = item("progress", in: app)
        XCTAssertTrue(progress.waitForExistence(timeout: 3), "Missing progress", file: file, line: line)
        let label = norwegian ? "Steg \(step) av 2" : "Step \(step) of 2"
        let readout = [progress.label, progress.value as? String].compactMap { $0 }.joined(separator: " ")
        XCTAssertTrue(readout.contains(label), readout, file: file, line: line)
        XCTAssertFalse(readout.contains("%"), file: file, line: line)
        XCTAssertFalse(progress.descendants(matching: .progressIndicator).firstMatch.exists, file: file, line: line)
    }

    func checkIntroduction(
        in app: XCUIApplication, reason: String, words: [String], norwegian: Bool = false,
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
        for id in ["pairQR.scan", "verify.call"] {
            let action = item(id, in: app)
            XCTAssertTrue(action.exists, id, file: file, line: line)
            XCTAssertFalse(action.label.isEmpty, id, file: file, line: line)
        }
        for id in ["pairQR.show", "code.shown", "code.field", "pairQR.image", "verify.check", "rotation.review"] {
            XCTAssertFalse(item(id, in: app).exists, id, file: file, line: line)
        }
    }
}
