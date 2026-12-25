import XCTest

/// Encryption through its real screens: setup, checking a partner's key, approving a device,
/// getting history back, removing a lost device, saving the key and starting over. The scenarios
/// use public comparison data and synthetic changes. No account, camera, network or Keychain access.
@MainActor
final class EncryptionJourneyUITests: XCTestCase {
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

    /// A changed key opens nothing until someone checks it. Codes that differ stop the check,
    /// and only the explicit confirmation returns to settings.
    func testANewKeyOpensNothingUntilItIsCheckedAndAMismatchGrantsNoAccess() {
        let app = launch("changed-key")
        checkIntroduction(in: app, reason: "partner", words: ["new code", "ask"])
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("pairQR.scan", in: app)
        visible("pairQR.problem", in: app)
        tap("pairQR.manual", in: app)
        let code = checkComparisonCode(in: app)
        visible("change", in: app)
        XCTAssertFalse(item("settings.status", in: app).exists)

        tap("verify.different", in: app)
        visible("recheck.mismatch", in: app)
        for id in ["recheck.match", "awaiting.show", "settings.status", "verify.check", "recheck.check"] {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
        capture(app, "mismatch-en")
        tap("verify.back", in: app)
        checkIntroduction(in: app, reason: "partner", words: ["new code", "ask"])
        XCTAssertFalse(item("recheck.mismatch", in: app).exists)

        tap("verify.call", in: app)
        XCTAssertEqual(checkComparisonCode(in: app), code)
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("verify.check", in: app)
        visible("settings.status", in: app)
        XCTAssertFalse(item("verify.check", in: app).exists)
    }

    func testAnotherDeviceNeedsExplicitApprovalAfterEnteringTheCode() {
        let app = launch("requests")
        visible("request.open", in: app)
        capture(app, "requests-en")
        tap("request.open", in: app)
        checkStep(1, in: app)
        XCTAssertFalse(item("request.approve", in: app).exists)
        XCTAssertFalse(item("code.field", in: app).exists)
        capture(app, "review-device-en")
        tap("request.next", in: app)
        visible("request.approve", in: app)
        checkStep(2, in: app)
        visible("request.codeExpiry", in: app)
        XCTAssertTrue(item("request.codeExpiry", in: app).label.hasPrefix("Code expires"))
        XCTAssertFalse(item("request.approve", in: app).isEnabled)
        tap("code.field", in: app)
        item("code.field", in: app).typeText("698D7A4B43444383013FD6960BFA397D\n")
        let approve = item("request.approve", in: app)
        XCTAssertTrue(approve.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(approve.isEnabled)
        capture(app, "approve-en")
        tap("request.back", in: app)
        visible("request.next", in: app)
        XCTAssertTrue(approve.waitForNonExistence(timeout: 4))
        tap("request.next", in: app)
        visible("request.approve", in: app)
        XCTAssertTrue(approve.isEnabled)
        tap("request.approve", in: app)
        XCTAssertTrue(approve.waitForNonExistence(timeout: 6))
        XCTAssertEqual(app.buttons.matching(identifier: "encryption.request.open").count, 1)
        tap("request.open", in: app)
        visible("request.decline", in: app)
        capture(app, "review-partner-en")
        tap("request.next", in: app)
        visible("request.approve", in: app)
        XCTAssertFalse(item("request.approve", in: app).isEnabled)
        tap("request.back", in: app)
        tap("request.decline", in: app)
        XCTAssertTrue(item("request.open", in: app).waitForNonExistence(timeout: 5))
        visible("settings.status", in: app)
    }
}

extension EncryptionJourneyUITests {
    func testRecoveryDistinguishesPersonalApprovalAndPartnerHistory() {
        let app = launch("recovery", norwegian: true)
        visible("recovery.refresh", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        XCTAssertFalse(item("recovery.device", in: app).exists)
        XCTAssertFalse(item("startOver", in: app).exists)
        capture(app, "recovery-nb")
        tap("recovery.otherWays", in: app)
        visible("recovery.device", in: app)
        checkStep(1, in: app, norwegian: true)
        capture(app, "recovery-choices-nb")
        tap("recovery.device", in: app)
        visible("request.cancelOwn", in: app)
        checkStep(2, in: app, norwegian: true)
        visible("code.shown", in: app)
        XCTAssertFalse(item("request.refresh", in: app).exists)
        XCTAssertFalse(item("pairQR.show", in: app).exists)
        checkDisclosure("request.where", detail: "request.where.detail", in: app)
        capture(app, "request-personal-nb")
        tap("request.cancelOwn", in: app)
        tap("recovery.otherWays", in: app)
        visible("recovery.partner", in: app)
        tap("recovery.partner", in: app)
        visible("recovery.partner.confirm", in: app)
        XCTAssertFalse(item("request.cancelOwn", in: app).exists)
        tap("recovery.partner.confirm", in: app)
        visible("request.cancelOwn", in: app)
        checkStep(2, in: app, norwegian: true)
        XCTAssertFalse(item("pairQR.show", in: app).exists)
        checkDisclosure("request.where", detail: "request.where.detail", in: app)
        capture(app, "request-partner-nb")
    }

    func testLostDeviceCanBeRemovedBeforeAppleAccountChanges() {
        let app = launch("settings")
        tap("settings.lostDevice", in: app)
        checkStep(1, in: app)
        let remove = item("remove.rotate", in: app)
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isEnabled)
        XCTAssertFalse(item("remove.appleAccount", in: app).exists)
        visible("remove.facts", in: app)
        capture(app, "lost-device-en")
        checkAppleAccountHelp(in: app)
        tap("remove.rotate", in: app)
        visible("remove.confirm", in: app)
        capture(app, "lost-device-confirm-en")
        tap("remove.cancel", in: app)
        visible("remove.rotate", in: app)
        XCTAssertFalse(item("verify.check", in: app).exists)
        tap("remove.rotate", in: app)
        tap("remove.confirm", in: app)
        checkStep(2, in: app)
        visible("rotation.consequences", in: app)
        capture(app, "local-choice-en")
        tap("rotation.lost", in: app)
        visible("rotation.lost.detail", in: app)
        capture(app, "lost-steps-en")
        tap("rotation.later", in: app)
        checkWaitingForPartner(in: app)
        capture(app, "one-way-en")
        let copy = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ").lowercased()
        XCTAssertTrue(copy.contains("signed out"))
        XCTAssertTrue(copy.contains("new code"))
        tap("awaiting.show", in: app)
        visible("code.shown", in: app)
        visible("pairQR.image", in: app)
        XCTAssertFalse(item("code.field", in: app).exists)
        tap("awaiting.show", in: app)
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
        checkCloudConsent(in: app, snapshot: "cloud-confirm-after-rotation-en")
    }

    private func checkWaitingForPartner(in app: XCUIApplication) {
        visible("awaiting.show", in: app)
        checkRefreshContext("awaiting.refresh", includes: "new code", in: app)
        for id in ["progress", "verify.call", "settings.status", "verify.check", "code.shown", "code.field"] {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
    }

    private func checkAppleAccountHelp(in app: XCUIApplication) {
        let steps = item("remove.appleAccount.steps", in: app)
        XCTAssertFalse(steps.exists)
        tap("remove.appleAccount.help", in: app)
        visible("remove.appleAccount.steps", in: app)
        let instructions = steps.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        for phrase in ["Find My", "AppleCare+", "Remove from Account", "reappear"] {
            XCTAssertTrue(instructions.contains(phrase), phrase)
        }
        tap("remove.appleAccount.help", in: app)
        XCTAssertTrue(steps.waitForNonExistence(timeout: 4))
    }

    private func checkCloudConsent(in app: XCUIApplication, snapshot: String = "cloud-confirm-en") {
        let save = item("settings.cloud.enable", in: app)
        visible("settings.cloud.enable", in: app)
        tap("settings.cloud.enable", in: app)
        visible("cloud.cancel", in: app)
        let alert = app.alerts.firstMatch
        let account = NSPredicate(format: "label CONTAINS %@", "Apple Account")
        XCTAssertTrue(alert.staticTexts.containing(account).firstMatch.exists)
        let help = NSPredicate(format: "label CONTAINS %@", "lost device could get your key")
        XCTAssertTrue(alert.staticTexts.containing(help).firstMatch.exists)
        capture(app, snapshot)
        tap("cloud.cancel", in: app)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(save.exists)
        tap("settings.cloud.enable", in: app)
        tap("cloud.confirm", in: app)
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        let status = item("settings.cloud", in: app)
        XCTAssertTrue(status.label.contains("Saved here") || (status.value as? String)?.contains("Saved here") == true)
    }
}

extension EncryptionJourneyUITests {
    /// A failed Keychain save keeps the new key on this phone, needs a fresh confirmation to try
    /// again, and can wait while the partner checks the new code.
    func testAFailedKeychainSaveNeedsNewConsentAndCanWaitForLater() {
        let app = launch("lost-retry", norwegian: true)
        tap("settings.lostDevice", in: app)
        checkStep(1, in: app, norwegian: true)
        XCTAssertTrue(item("remove.facts", in: app).label.contains("iCloud-nøkkelring"))
        tap("remove.rotate", in: app)
        tap("remove.confirm", in: app)
        visible("rotation.later", in: app)
        checkStep(2, in: app, norwegian: true)
        checkSaveContext(in: app, norwegian: true)
        tap("rotation.save", in: app)
        tap("cloud.confirm", in: app)
        XCTAssertTrue(item("rotation.save", in: app).wait(for: \.label, toEqual: "Prøv å lagre igjen", timeout: 5))
        checkSaveContext(in: app, norwegian: true, retry: true)
        capture(app, "save-retry-nb")
        tap("rotation.save", in: app)
        visible("cloud.confirm", in: app)
        tap("cloud.cancel", in: app)
        tap("rotation.later", in: app)

        // This phone already checked its partner, so only the partner needs the new code.
        visible("awaiting.show", in: app)
        for id in ["progress", "verify.call", "verify.check", "code.shown", "code.field", "pairQR.scan"] {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
        tap("rotation.review", in: app)
        visible("rotation.resumed", in: app)
        tap("rotation.later", in: app)
        XCTAssertTrue(item("rotation.later", in: app).waitForNonExistence(timeout: 4))
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertTrue(item("rotation.review", in: app).exists)
    }

    func testAnOlderBackupAndAMissingKeyOfferRetryBeforeReset() {
        let app = launch("repair-missing")
        visible("recovery.refresh", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        XCTAssertFalse(item("recovery.otherWays", in: app).exists)
        capture(app, "repair-missing-en")
        tap("recovery.refresh", in: app)
        XCTAssertFalse(item("recovery.device", in: app).exists)
        XCTAssertFalse(item("recovery.partner", in: app).exists)
        tap("startOver", in: app)
        visible("startOver.review", in: app)
        XCTAssertFalse(item("progress", in: app).exists)
        tap("startOver.review", in: app)
        tap("startOver.cancel", in: app)
        tap("recovery.back", in: app)
        visible("recovery.refresh", in: app)
        tap("startOver", in: app)
        tap("startOver.review", in: app)
        tap("startOver.confirm", in: app)
        checkIntroduction(in: app, reason: "startedOver", words: ["started over", "new code"])
        XCTAssertFalse(item("settings.status", in: app).exists)
    }
}
