import XCTest

extension EncryptionJourneyUITests {
    func launch(_ scenario: String, norwegian: Bool = false, compact: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        if compact { app.launchEnvironment["PAEONIA_COMPACT_ENCRYPTION_TEST"] = "1" }
        app.launchEnvironment["PAEONIA_SCENARIO"] = switch scenario {
        case "you": "settings"
        case "pairing-invite-ready", "paywall-paired": scenario
        default: "encryption-\(scenario)"
        }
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

    // At AX5 a switch can report itself hittable while only the first
    // line of its label has scrolled into view and the thumb is offscreen.
    func revealFully(
        _ row: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let viewport = app.frame.insetBy(dx: 0, dy: 48)
        for _ in 0..<8 where !viewport.contains(row.frame) || !row.isHittable {
            let down = row.frame.midY > viewport.midY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.72 : 0.34))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.34 : 0.72))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(app.frame.contains(row.frame), file: file, line: line)
        XCTAssertTrue(row.isHittable, file: file, line: line)
    }

    func checkCopyRemovalTargets(in app: XCUIApplication, copies: XCUIElementQuery) {
        let summary = item("unconfirmed.summary", in: app)
        let trash = copies.element(boundBy: 0)
        XCTAssertTrue(trash.label.contains("Minne"))
        XCTAssertTrue(copies.element(boundBy: 1).label.contains("Melding"))
        XCTAssertFalse(summary.frame.intersects(trash.frame))
        // A 44 pt edge on Duo can come back as 43.99999999999994.
        let minimum: CGFloat = 44 - 1e-9
        XCTAssertGreaterThanOrEqual(trash.frame.width, minimum)
        XCTAssertGreaterThanOrEqual(trash.frame.height, minimum)
        tap("unconfirmed.summary", in: app)
        XCTAssertFalse(item("unconfirmed.confirm", in: app).exists)
    }

    func assertCopyConfirmation(
        in app: XCUIApplication, kind: String, not other: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let labels = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined()
        XCTAssertTrue(labels.contains(kind), file: file, line: line)
        XCTAssertTrue(labels.contains("2026"), file: file, line: line)
        XCTAssertFalse(labels.contains(other), file: file, line: line)
        XCTAssertFalse(labels.contains("siste båten"), file: file, line: line)
    }

    func checkDisclosure(
        _ id: String, detail: String, in app: XCUIApplication, snapshot: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let body = item(detail, in: app)
        XCTAssertFalse(body.exists, file: file, line: line)
        tap(id, in: app, file: file, line: line)
        XCTAssertTrue(body.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertFalse(body.label.isEmpty, file: file, line: line)
        if let snapshot { capture(app, snapshot) }
        tap(id, in: app, file: file, line: line)
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), file: file, line: line)
    }

    func checkLostDeviceHelp(in app: XCUIApplication, snapshot: String) {
        let help = item("renew.why.detail", in: app)
        XCTAssertFalse(help.exists)
        let remove = item("renew.remove", in: app)
        let before = remove.frame.midY
        tap("renew.why", in: app)
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        let lines = help.staticTexts.allElementsBoundByIndex
        let instructions = lines.map(\.label).joined(separator: " ")
        for phrase in ["Merk enheten som mistet", "Hvor er", "passordet", "AppleCare+",
                       "Innstillinger", "Fjern fra konto", "dukke opp igjen"] {
            XCTAssertTrue(instructions.contains(phrase), "Missing safeguard: \(phrase)")
        }
        XCTAssertTrue(remove.isEnabled)
        XCTAssertEqual(remove.frame.midY, before, accuracy: 1, "Help must not move the sign-out button")
        XCTAssertLessThanOrEqual(help.frame.maxY, remove.frame.minY)
        for line in lines {
            revealFully(line, in: app)
        }
        capture(app, snapshot)
        revealFully(item("renew.why", in: app), in: app)
        tap("renew.why", in: app)
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
    }

    func deviceRow(in app: XCUIApplication, suffix: String) -> XCUIElement {
        let matching = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", suffix, suffix)
        return app.descendants(matching: .any).matching(matching).firstMatch
    }
}
