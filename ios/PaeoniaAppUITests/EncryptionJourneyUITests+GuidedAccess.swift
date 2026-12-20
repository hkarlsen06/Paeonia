import XCTest

extension EncryptionJourneyUITests {
    func testAnUnconfirmedSaveStaysReadableInSettingsAtAX5() throws {
        try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        for norwegian in [false, true] {
            let app = launch("settings-uncertain", norwegian: norwegian)
            visible("settings.cloud.enable", in: app)
            let save = item("settings.cloud.enable", in: app)
            revealFully(save, in: app)
            tap("settings.cloud.enable", in: app)
            tap("cloud.confirm", in: app)
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
            // The temporary banner can cover the permanent Keychain status.
            let close = app.buttons["app.banner.dismiss"]
            if close.waitForExistence(timeout: 2) {
                close.tap()
                XCTAssertTrue(close.waitForNonExistence(timeout: 3))
            }
            let status = item("settings.cloud", in: app)
            revealFully(status, in: app)
            let expected = norwegian ? "Kunne ikke bekrefte lagringen" : "Couldn’t confirm the save"
            XCTAssertTrue(status.label.contains(expected) || (status.value as? String)?.contains(expected) == true)
            XCTAssertLessThanOrEqual(status.frame.maxY, save.frame.minY)
            XCTAssertTrue(save.isEnabled)
            capture(app, norwegian ? "uncertain-status-ax5-nb" : "uncertain-status-ax5-en")
        }
    }

    func testCompactKeyChoiceInEnglish() throws {
        try checkCompactChoice(norwegian: false, atAX5: false)
    }

    func testCompactKeyChoiceInNorwegian() throws {
        try checkCompactChoice(norwegian: true, atAX5: false)
    }

    func testCompactKeyChoiceInEnglishAtAX5() throws {
        try checkCompactChoice(norwegian: false, atAX5: true)
    }

    func testCompactKeyChoiceInNorwegianAtAX5() throws {
        try checkCompactChoice(norwegian: true, atAX5: true)
    }

    func testPartnerWaitCanReconnectWithoutCountingDown() {
        let app = launch("awaiting-offline", norwegian: true)
        visible("awaiting.offline", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        tap("awaiting.refresh", in: app)
        visible("signOut", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        capture(app, "awaiting-offline-nb")
    }

    func testMissingDeviceReviewAndRetryAtAX5InEnglish() throws {
        try checkMissingDevice(norwegian: false)
    }

    func testMissingDeviceReviewAndRetryAtAX5InNorwegian() throws {
        try checkMissingDevice(norwegian: true)
    }

    private func checkMissingDevice(norwegian: Bool) throws {
        try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        let app = launch("lost-retry", norwegian: norwegian)
        let key = norwegian ? "lost-ax5-nb" : "lost-ax5-en"
        tap("settings.lostDevice", in: app)
        checkStep(1, in: app, norwegian: norwegian)
        let facts = item("remove.facts", in: app)
        XCTAssertTrue(facts.label.contains(norwegian ? "iCloud-nøkkelring" : "iCloud Keychain"))
        capture(app, key + "-review")
        tap("remove.rotate", in: app)
        tap("remove.confirm", in: app)
        visible("rotation.later", in: app)
        checkStep(2, in: app, norwegian: norwegian)
        checkSaveContext(in: app, norwegian: norwegian)
        tap("rotation.lost", in: app)
        visible("rotation.lost.detail", in: app)
        let instructions = norwegian ? ["Senere", "Hvor er", "passordet", "Fjern fra konto"]
            : ["Later", "Find My", "password", "Remove from Account"]
        for phrase in instructions {
            let predicate = NSPredicate(format: "label CONTAINS %@", phrase)
            XCTAssertTrue(app.staticTexts.containing(predicate).firstMatch.exists, phrase)
        }
        capture(app, key + "-help")
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        let retry = item("rotation.save", in: app)
        let label = norwegian ? "Prøv å lagre igjen" : "Try saving again"
        XCTAssertTrue(retry.wait(for: \.label, toEqual: label, timeout: 5))
        checkSaveContext(in: app, norwegian: norwegian, retry: true)
        let feedback = item("rotation.retry", in: app)
        XCTAssertTrue(feedback.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertLessThanOrEqual(feedback.frame.maxY, retry.frame.minY)
        revealFully(retry, in: app)
        capture(app, key + "-try-again")
        tap("rotation.save", in: app)
        visible("cloud.confirm", in: app)
        tap("cloud.cancel", in: app)
        tap("rotation.later", in: app)
        try checkPartnerWait(in: app, norwegian: norwegian, name: key)
    }

    private func checkCompactChoice(norwegian: Bool, atAX5: Bool) throws {
        if atAX5 {
            try SimulatorTextSizeSettings(testCase: self).require(.largestAccessibility)
        }
        let name = "compact-" + (atAX5 ? "ax5-" : "") + (norwegian ? "nb" : "en")
        let app = launch("renew", norwegian: norwegian, compact: true)
        checkStep(1, in: app, norwegian: norwegian)
        let progress = item("progress", in: app)
        XCTAssertEqual(progress.label, norwegian ? "Enhetene dine" : "Your devices")
        XCTAssertLessThanOrEqual(progress.frame.width, 344)
        capture(app, name + "-review")
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        visible("rotation.later", in: app)
        checkStep(2, in: app, norwegian: norwegian)
        XCTAssertEqual(progress.label, norwegian ? "Enhetene dine" : "Your devices")
        XCTAssertTrue(progress.isHittable)
        capture(app, name + "-choice")
        if !atAX5 {
            // Count the initial decision once in each language. Navigation and
            // the optional instructions don't belong to the reading load here.
            let words = try decisionWordCount(app.snapshot())
            XCTAssertGreaterThan(words, 0)
            XCTAssertLessThanOrEqual(words, 42, "Keep the risk visible and put recovery details behind a tap.")
        }
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        try checkRecoveryControls(app, name: name, norwegian: norwegian, atAX5: atAX5)
    }

    private func decisionWordCount(_ node: XCUIElementSnapshot) -> Int {
        if node.identifier == "encryption.progress" || node.elementType == .statusBar { return 0 }
        if !node.label.isEmpty, node.elementType == .button || node.elementType == .staticText ||
            node.identifier.hasPrefix("encryption.") {
            return node.label.split(whereSeparator: \.isWhitespace).count
        }
        return node.children.reduce(0) { $0 + decisionWordCount($1) }
    }

    private func checkRecoveryControls(_ app: XCUIApplication, name: String, norwegian: Bool, atAX5: Bool) throws {
        let facts = item("rotation.consequences", in: app)
        XCTAssertTrue(facts.label.contains(norwegian ? "historikken" : "history"))
        XCTAssertFalse(item("rotation.return", in: app).exists)
        let laterHelp = item("rotation.options", in: app).frame
        let lostHelp = item("rotation.lost", in: app).frame
        XCTAssertGreaterThanOrEqual(lostHelp.midY - laterHelp.midY, 44 - 1e-9)
        XCTAssertLessThanOrEqual(laterHelp.maxY, lostHelp.minY + 1e-9)
        let save = item("rotation.save", in: app)
        let later = item("rotation.later", in: app)
        let before = save.frame.midY
        tap("rotation.options", in: app)
        let options = item("rotation.options.detail", in: app)
        XCTAssertTrue(options.waitForExistence(timeout: 4))
        XCTAssertTrue(options.label.contains(norwegian ? "godkjenne" : "approve"))
        XCTAssertTrue(options.label.localizedCaseInsensitiveContains(norwegian ? "partneren" : "partner"))
        let settings = item("rotation.return", in: app)
        XCTAssertTrue(settings.label.contains(norwegian ? "Kryptering og enheter" : "Encryption & devices"))
        if !atAX5 {
            XCTAssertEqual(save.frame.midY, before, accuracy: 1, "Help must not move the save button")
            XCTAssertLessThanOrEqual(settings.frame.maxY, save.frame.minY)
        }
        capture(app, name + "-options")
        tap("rotation.options", in: app)
        XCTAssertTrue(options.waitForNonExistence(timeout: 3))
        XCTAssertFalse(save.frame.intersects(later.frame))
        tap("rotation.save", in: app)
        visible("cloud.confirm", in: app)
        tap("cloud.cancel", in: app)
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        revealFully(later, in: app)
        capture(app, name + "-actions")
        tap("rotation.later", in: app)
        inspectReconnection(in: app, norwegian: norwegian, name: name)
        XCTAssertTrue(item("rotation.review", in: app).exists)
        if atAX5 {
            try inspectComparison(in: app, norwegian: norwegian, name: name)
        }
    }

    private func inspectReconnection(in app: XCUIApplication, norwegian: Bool, name: String) {
        let words = norwegian ? ["logget ut", "ny kode"] : ["signed out", "new code"]
        checkIntroduction(in: app, reason: "signedOut", words: words, norwegian: norwegian)
        XCTAssertTrue(item("progress", in: app).isHittable)
        capture(app, name + "-intro")
        revealFully(item("verify.call", in: app), in: app)
        capture(app, name + "-choices")
        XCTAssertFalse(item("rotation.review", in: app).exists)
        tap("verify.later", in: app)
        visible("rotation.review", in: app)
        let link = item("rotation.review", in: app)
        XCTAssertFalse(link.frame.intersects(item("verify.call", in: app).frame))
        // On a folded Duo the opened help reaches under the pinned Sign out, which
        // would take the tap. Scroll the link above it, as a person would.
        let signOut = item("signOut", in: app)
        for _ in 0..<4 where link.frame.maxY > signOut.frame.minY {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow, thenHoldForDuration: 0.1
            )
        }
        XCTAssertLessThanOrEqual(link.frame.maxY, signOut.frame.minY)
        revisitDeferredSave(in: app)
    }

    private func inspectComparison(in app: XCUIApplication, norwegian: Bool, name: String) throws {
        let scan = item("pairQR.scan", in: app)
        let call = item("verify.call", in: app)
        revealFully(scan, in: app)
        XCTAssertFalse(scan.frame.intersects(call.frame))
        XCTAssertNotEqual(call.label, scan.label)
        revealFully(call, in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        call.tap()
        checkComparisonCode(in: app, norwegian: norwegian)
        let code = item("code.shown", in: app)
        let progress = item("progress", in: app)
        XCTAssertLessThanOrEqual(code.frame.width, progress.frame.width + 1)
        capture(app, name + "-compare")
        let check = item("verify.check", in: app)
        let mismatch = item("verify.different", in: app)
        for action in [check, mismatch] {
            revealFully(action, in: app)
            XCTAssertFalse(action.label.isEmpty)
            XCTAssertFalse(action.frame.intersects(code.frame))
        }
        XCTAssertNotEqual(check.label, mismatch.label)
        XCTAssertFalse(check.frame.intersects(mismatch.frame))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        capture(app, name + "-compare-actions")
        mismatch.tap()
        visible("recheck.mismatch", in: app)
        XCTAssertFalse(item("settings.status", in: app).exists)
    }

    // This installation recognizes the partner it already checked. Only
    // the partner needs the new code, even after an unsuccessful save.
    private func checkPartnerWait(in app: XCUIApplication, norwegian: Bool, name: String) throws {
        visible("awaiting.show", in: app)
        let copy = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ").lowercased()
        let words = norwegian ? ["logget ut", "partneren din må sjekke", "nye koden"] :
            ["signed out", "your partner needs to check", "new code"]
        for word in words { XCTAssertTrue(copy.contains(word), word) }
        for id in ["progress", "verify.call", "verify.check", "code.shown", "code.field", "pairQR.scan"] {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
        capture(app, name + "-waiting")
        let link = item("rotation.review", in: app)
        revealFully(link, in: app)
        XCTAssertFalse(link.frame.intersects(item("awaiting.show", in: app).frame))
        XCTAssertFalse(link.frame.intersects(item("awaiting.refresh", in: app).frame))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion])
        revisitDeferredSave(in: app)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("progress", in: app).exists)
        XCTAssertTrue(item("rotation.review", in: app).exists)
    }

    private func revisitDeferredSave(in app: XCUIApplication) {
        tap("rotation.review", in: app)
        visible("rotation.later", in: app)
        let resumed = item("rotation.resumed", in: app)
        XCTAssertTrue(resumed.exists)
        XCTAssertFalse(resumed.descendants(matching: .any)["encryption.progress"].exists)
        XCTAssertFalse(item("progress", in: app).isHittable)
        // At the largest type size XCTest can target the corner of a partly
        // visible Later button and hit Save instead.
        revealFully(item("rotation.later", in: app), in: app)
        tap("rotation.later", in: app)
        XCTAssertTrue(item("rotation.later", in: app).waitForNonExistence(timeout: 4))
    }
}
