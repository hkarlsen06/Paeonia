import XCTest

extension EncryptionJourneyUITests {
    func testReinstallOffersRecoveryBeforeAskingMyPartner() {
        let app = launch("renew", norwegian: true)
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        visible("rotation.later", in: app)
        checkStep(2, in: app, norwegian: true)
        checkSaveContext(in: app, norwegian: true)
        XCTAssertFalse(item("verify.next", in: app).exists)
        capture(app, "local-choice-nb")
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"])
        chooseHowToCheck(in: app, norwegian: true)
        XCTAssertFalse(item("settings.status", in: app).exists)
    }

    func testTheDeviceListStartsWithTheConsequencesAndItsOwnStep() {
        let app = launch("renew")
        visible("renew.keeps", in: app)
        checkStep(1, in: app)
        XCTAssertFalse(item("rotation.save", in: app).exists)
    }

    func testRemovalBeforePairingCanWaitForAKeychainSave() {
        let app = launch("unpaired")
        tap("settings.lostDevice", in: app)
        tap("remove.rotate", in: app)
        tap("remove.confirm", in: app)
        visible("rotation.later", in: app)
        checkStep(2, in: app)
        tap("rotation.options", in: app)
        let instructions = item("rotation.options.detail", in: app).label.lowercased()
        XCTAssertTrue(instructions.contains("approve"))
        XCTAssertFalse(instructions.contains("partner"))
        tap("rotation.options", in: app)
        tap("rotation.later", in: app)
        visible("settings.cloud.enable", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        capture(app, "local-return-en")
        tap("settings.cloud.enable", in: app)
        tap("cloud.confirm", in: app)
        XCTAssertTrue(item("settings.cloud.enable", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(item("verify.next", in: app).exists)
    }

    func testAnInterruptedSaveExplainsTheConnectionAndRequiresFreshConsent() {
        for norwegian in [false, true] {
            let app = launch("renew-offline", norwegian: norwegian, compact: true)
            tap("renew.remove", in: app)
            tap("remove.confirm", in: app)
            tap("rotation.save", in: app)
            tap("cloud.confirm", in: app)
            checkSaveContext(in: app, norwegian: norwegian, retry: true)
            let problem = item("rotation.retry", in: app).label
            XCTAssertTrue(problem.contains(norwegian ? "nettet" : "connection"))
            XCTAssertFalse(problem.contains("iCloud"))
            visible("rotation.later", in: app)
            capture(app, norwegian ? "save-offline-nb" : "save-offline-en")
            tap("rotation.save", in: app)
            tap("cloud.cancel", in: app)
            checkStep(2, in: app, norwegian: norwegian)
            tap("rotation.later", in: app)
            checkIntroduction(
                in: app, reason: "signedOut",
                words: norwegian ? ["logget ut", "ny kode"] : ["signed out", "new code"]
            )
            chooseHowToCheck(in: app, norwegian: norwegian)
            tap("verify.later", in: app)
            visible("rotation.review", in: app)
        }
    }

    func testAnUnconfirmedSaveNeverClaimsTheKeyStayedHere() {
        for norwegian in [false, true] {
            let app = launch("renew-uncertain", norwegian: norwegian, compact: true)
            tap("renew.remove", in: app)
            tap("remove.confirm", in: app)
            tap("rotation.save", in: app)
            tap("cloud.confirm", in: app)
            visible("rotation.done", in: app)
            let problem = item("rotation.retry", in: app).label
            XCTAssertTrue(problem.contains(norwegian ? "kan allerede" : "may already"))
            XCTAssertFalse(item("rotation.later", in: app).exists)
            XCTAssertFalse(item("rotation.options", in: app).exists)
            capture(app, norwegian ? "save-uncertain-nb" : "save-uncertain-en")
            tap("rotation.done", in: app)
            checkIntroduction(
                in: app, reason: "signedOut",
                words: norwegian ? ["logget ut", "ny kode"] : ["signed out", "new code"]
            )
            chooseHowToCheck(in: app, norwegian: norwegian)
            XCTAssertFalse(item("rotation.review", in: app).exists)
        }
    }

    func testSaveFailureKeepsLaterAndNeedsNewConsentOnRetry() {
        let app = launch("renew-retry")
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        checkStep(2, in: app)
        checkSaveContext(in: app)
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        visible("rotation.later", in: app)
        let retry = item("rotation.save", in: app)
        XCTAssertEqual(retry.label, "Try saving again")
        checkSaveContext(in: app, retry: true)
        let failure = item("rotation.retry", in: app)
        XCTAssertTrue(failure.label.contains("iCloud Keychain"))
        XCTAssertTrue(failure.wait(for: \.isHittable, toEqual: true, timeout: 3))
        XCTAssertLessThanOrEqual(failure.frame.maxY, retry.frame.minY)
        XCTAssertFalse(item("verify.next", in: app).exists)
        capture(app, "local-retry-en")
        checkHelpAfterSaveFailure(in: app, name: "retry-help-en")
        tap("rotation.save", in: app)
        tap("cloud.cancel", in: app)
        checkStep(2, in: app)
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["signed out", "new code"])
        chooseHowToCheck(in: app)
        XCTAssertFalse(item("rotation.review", in: app).exists)
        XCTAssertFalse(item("settings.status", in: app).exists)
        capture(app, "local-saved-en")
    }

    func testDeferredSaveCanResumeWhileWaitingForPartner() {
        let app = launch("renew-retry", norwegian: true)
        tap("renew.remove", in: app)
        tap("remove.confirm", in: app)
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        XCTAssertEqual(item("rotation.save", in: app).label, "Prøv å lagre igjen")
        checkSaveContext(in: app, norwegian: true, retry: true)
        checkHelpAfterSaveFailure(in: app, name: "retry-help-nb")
        tap("rotation.later", in: app)
        checkIntroduction(in: app, reason: "signedOut", words: ["logget ut", "ny kode"])
        chooseHowToCheck(in: app, norwegian: true)
        XCTAssertFalse(item("rotation.review", in: app).exists)
        tap("verify.later", in: app)
        visible("rotation.review", in: app)
        capture(app, "deferred-save-nb")
        let review = item("rotation.review", in: app)
        let next = item("verify.next", in: app)
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        XCTAssertFalse(
            review.frame.intersects(next.frame),
            "Recovery must be separate from Enter code. Recovery \(review.frame), Enter code \(next.frame)."
        )
        tap("rotation.review", in: app)
        visible("rotation.save", in: app)
        checkSaveContext(in: app, norwegian: true, resumed: true)
        tap("rotation.later", in: app)
        XCTAssertTrue(item("rotation.save", in: app).waitForNonExistence(timeout: 5))
        tap("rotation.review", in: app)
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        XCTAssertTrue(item("rotation.review", in: app).waitForNonExistence(timeout: 5))
        visible("verify.next", in: app)
        XCTAssertFalse(item("settings.status", in: app).exists)
    }

    private func checkHelpAfterSaveFailure(in app: XCUIApplication, name: String) {
        let retry = item("rotation.save", in: app)
        let before = retry.frame.midY
        tap("rotation.lost", in: app)
        visible("rotation.lost.detail", in: app)
        let advice = item("rotation.lost.detail", in: app)
        let warning = item("rotation.retry", in: app)
        XCTAssertTrue(warning.exists)
        capture(app, name)
        XCTAssertEqual(retry.frame.midY, before, accuracy: 1)
        XCTAssertLessThanOrEqual(advice.frame.maxY, warning.frame.minY)
        XCTAssertLessThanOrEqual(warning.frame.maxY, retry.frame.minY)
        XCTAssertTrue(item("rotation.later", in: app).isHittable)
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
}
