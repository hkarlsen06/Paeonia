import XCTest

/// The scenarios use public comparison data, synthetic changes and a bundled
/// illustration. No account, camera, network or Keychain access.
@MainActor
final class EncryptionJourneyUITests: XCTestCase {
    func testYouShowsEncryptionBesideTheProfileAndSeparateFromSafety() {
        let app = launch("you", norwegian: true)
        let row = app.buttons["settings.encryption"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(app.buttons["settings.profile"].isHittable)
        XCTAssertTrue(app.buttons["settings.privacy"].isHittable)
        capture(app, "you-nb")
        row.tap()
        visible("settings.status", in: app)
        capture(app, "you-encryption-nb")
    }

    func testEarlierHistoryCanBeRequestedAndCancelledWithoutStartingOver() {
        let app = launch("history")
        visible("settings.history", in: app)
        capture(app, "history-en")
        tap("settings.history", in: app)
        visible("code.shown", in: app)
        tap("request.cancelOwn", in: app)
        visible("settings.history", in: app)
    }
}

extension EncryptionJourneyUITests {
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

    func testTrustedDeviceCanManageKeysBeforePairing() {
        let app = launch("pairing-invite-ready")
        // The invite's pinned controls overlap offscreen rows in the accessibility tree.
        visible("account.open", in: app)
        app.swipeUp()
        capture(app, "invite-footer-en")
        tap("account.open", in: app)
        visible("settings.status", in: app)
        XCTAssertFalse(item("settings.pairCode", in: app).exists)
        visible("settings.cloud", in: app)
        capture(app, "invite-settings-en")
        tap("account.close", in: app)
        XCTAssertTrue(item("settings.status", in: app).waitForNonExistence(timeout: 5))
    }

    func testTrustedDeviceCanManageKeysAfterSubscriptionEnds() {
        let app = launch("paywall-paired", norwegian: true)
        visible("account.open", in: app)
        app.swipeUp()
        capture(app, "paywall-footer-nb")
        tap("account.open", in: app)
        visible("settings.status", in: app)
        visible("settings.pairCode", in: app)
        capture(app, "paywall-settings-nb")
        tap("account.close", in: app)
        XCTAssertTrue(item("settings.status", in: app).waitForNonExistence(timeout: 5))
    }
}

extension EncryptionJourneyUITests {
    func testOfflineAccessMakesNoClaimAboutARecoveryKey() {
        let app = launch("offline")
        visible("settings.refresh", in: app)
        capture(app, "offline-en")
        XCTAssertFalse(item("settings.status", in: app).exists)
        XCTAssertFalse(item("settings.pairCode", in: app).exists)
        XCTAssertFalse(item("settings.cloud", in: app).exists)
        XCTAssertFalse(item("settings.cloud.enable", in: app).exists)
        tap("settings.guide", in: app)
        visible("guide", in: app)
    }

    func testUnconfirmedCopiesStayUntilRemovalIsConfirmed() {
        let app = launch("unconfirmed", norwegian: true)
        let copies = app.buttons.matching(identifier: "encryption.unconfirmed.remove")
        visible("settings.unconfirmed", in: app)
        XCTAssertEqual(copies.count, 0)
        XCTAssertFalse(item("unconfirmed.writing", in: app).exists)
        tap("settings.unconfirmed", in: app)
        visible("unconfirmed.remove", in: app)
        visible("unconfirmed.writing", in: app)
        XCTAssertTrue(item("unconfirmed.writing", in: app).label.contains("siste båten"))
        XCTAssertEqual(copies.count, 2)
        checkCopyRemovalTargets(in: app, copies: copies)
        capture(app, "unconfirmed-nb")
        tap("unconfirmed.remove", in: app)
        visible("unconfirmed.confirm", in: app)
        assertCopyConfirmation(in: app, kind: "Minne", not: "Melding")
        capture(app, "unconfirmed-confirm-nb")
        tap("unconfirmed.cancel", in: app)
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(copies.count, 2)

        tap("unconfirmed.remove", in: app)
        tap("unconfirmed.confirm", in: app)
        XCTAssertTrue(copies.element(boundBy: 1).waitForNonExistence(timeout: 5))
        XCTAssertFalse(item("unconfirmed.writing", in: app).exists)
        XCTAssertEqual(copies.count, 1)
        tap("unconfirmed.remove", in: app)
        visible("unconfirmed.confirm", in: app)
        assertCopyConfirmation(in: app, kind: "Melding", not: "Minne")
        tap("unconfirmed.confirm", in: app)
        XCTAssertTrue(item("settings.unconfirmed", in: app).waitForNonExistence(timeout: 5))
        XCTAssertEqual(copies.count, 0)
        // Removing the local copies cannot establish a fresh device check while offline.
        visible("settings.refresh", in: app)
        XCTAssertFalse(item("settings.status", in: app).exists)
        XCTAssertFalse(item("settings.pairCode", in: app).exists)
    }

    func testIllustrationRejectsTheWrongKeyAndStartsAgain() {
        let app = launch("settings")
        visible("settings.status", in: app)
        // Both were added the same day. Match each installation to its own screen.
        for suffix in ["F3A71B", "7B19AE"] {
            XCTAssertTrue(deviceRow(in: app, suffix: suffix).waitForExistence(timeout: 5))
        }
        capture(app, "devices-en")
        tap("settings.guide", in: app)
        visible("guide.illustration", in: app)
        capture(app, "guide-en")
        tap("guide.illustration", in: app)
        visible("illustration.seal", in: app)
        visible("illustration.letter", in: app)
        XCTAssertFalse(item("illustration.open", in: app).exists)
        capture(app, "sample-en")
        tap("illustration.seal", in: app)
        visible("illustration.waiting", in: app)
        visible("illustration.wire", in: app)
        // The story goes in order: Paeonia tries first, then the partner.
        XCTAssertFalse(item("illustration.open", in: app).exists)
        capture(app, "sealed-en")
        tap("illustration.differentKey", in: app)
        visible("illustration.rejected", in: app)
        XCTAssertFalse(item("illustration.opened", in: app).exists)
        tap("illustration.open", in: app)
        visible("illustration.opened", in: app)
        visible("illustration.done", in: app)
        capture(app, "opened-en")
        tap("illustration.restart", in: app)
        visible("illustration.seal", in: app)
        XCTAssertFalse(item("illustration.opened", in: app).exists)
        XCTAssertFalse(item("illustration.wire", in: app).exists)
        tap("illustration.seal", in: app)
        visible("illustration.differentKey", in: app)
        tap("illustration.differentKey", in: app)
        visible("illustration.open", in: app)
        tap("illustration.open", in: app)
        visible("illustration.done", in: app)
        tap("illustration.done", in: app)
        visible("guide.illustration", in: app)
    }

    func testCodeComparisonStillWorksWithoutACamera() {
        let app = launch("settings", norwegian: true)
        visible("settings.status", in: app)
        capture(app, "devices-nb")
        tap("settings.pairCode", in: app)
        visible("pairQR.show", in: app)
        checkStep(1, in: app, norwegian: true)
        visible("pairQR.scan", in: app)
        visible("verify.call", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("code.field", in: app).exists)
        capture(app, "compare-nb")
        tap("pairQR.show", in: app)
        visible("pairQR.image", in: app)
        checkStep(2, in: app, norwegian: true)
        capture(app, "qr-nb")
        tap("verify.back", in: app)
        visible("pairQR.scan", in: app)
        checkStep(1, in: app, norwegian: true)
        tap("pairQR.scan", in: app)
        visible("pairQR.problem", in: app)
        XCTAssertFalse(item("recheck.match", in: app).exists)
        capture(app, "no-camera-nb")
        tap("pairQR.manual", in: app)
        checkComparisonCode(in: app, norwegian: true)
        XCTAssertFalse(item("recheck.match", in: app).exists)
        tap("recheck.check", in: app)
        visible("recheck.match", in: app)
        XCTAssertFalse(item("recheck.mismatch", in: app).exists)
        checkDisclosure("verify.whyToggle", detail: "verify.why", in: app)
        XCTAssertTrue(item("recheck.match", in: app).exists)
    }

    func testScanningShowsTheCheckWithoutConfirmingANewKey() {
        let app = launch("scan")
        checkIntroduction(in: app, reason: "partner", words: ["new code", "ask"])
        tap("pairQR.scan", in: app)
        visible("verify.check", in: app)
        checkStep(2, in: app)
        visible("change", in: app)
        XCTAssertFalse(item("code.field", in: app).exists)
        let check = item("verify.check", in: app)
        XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(app.frame.contains(check.frame))
        capture(app, "scan-confirm-en")
        XCTAssertTrue(check.isEnabled)
        XCTAssertFalse(item("settings.status", in: app).exists)
        check.tap()
        visible("settings.status", in: app)
    }

    func testScanningInSettingsStillNeedsAnExplicitCheck() {
        let app = launch("rescan", norwegian: true)
        checkStep(1, in: app, norwegian: true)
        tap("pairQR.scan", in: app)
        let check = item("recheck.check", in: app)
        XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 4))
        checkStep(2, in: app, norwegian: true)
        XCTAssertTrue(app.frame.contains(check.frame))
        XCTAssertTrue(check.isEnabled)
        XCTAssertFalse(item("recheck.match", in: app).exists)
        capture(app, "scan-confirm-nb")
        check.tap()
        visible("recheck.match", in: app)
    }

    func testOwnAndUnrelatedQRsCannotConfirmTheConnection() {
        for scenario in ["own-scan", "bad-scan"] {
            let app = launch(scenario)
            tap("pairQR.scan", in: app)
            visible("pairQR.problem", in: app)
            let feedback = item("pairQR.problem", in: app).label
            XCTAssertTrue(feedback.localizedCaseInsensitiveContains("partner"), feedback)
            XCTAssertEqual(feedback.localizedCaseInsensitiveContains("your code"), scenario == "own-scan", feedback)
            capture(app, scenario + "-en")
            tap("pairQR.close", in: app)
            XCTAssertTrue(item("pairQR.problem", in: app).waitForNonExistence(timeout: 4))
            visible("pairQR.scan", in: app)
            checkStep(1, in: app)
            for id in ["verify.check", "code.field", "recheck.match", "awaiting.show", "settings.status"] {
                XCTAssertFalse(item(id, in: app).exists, id)
            }
        }
    }

    func testAMismatchDoesNotGrantAccess() {
        for scenario in ["verify", "recheck"] {
            let app = launch(scenario)
            tap("verify.call", in: app)
            checkComparisonCode(in: app)
            XCTAssertFalse(item("recheck.mismatch", in: app).exists)
            tap("verify.different", in: app)
            visible("recheck.mismatch", in: app)
            XCTAssertFalse(item("recheck.match", in: app).exists)
            XCTAssertFalse(item("awaiting.show", in: app).exists)
            XCTAssertFalse(item("settings.status", in: app).exists)
            XCTAssertFalse(item("verify.check", in: app).exists)
            XCTAssertFalse(item("recheck.check", in: app).exists)
            capture(app, scenario + "-mismatch-en")
            tap("verify.back", in: app)
            visible("verify.call", in: app)
            checkStep(1, in: app)
            XCTAssertFalse(item("code.shown", in: app).exists)
            XCTAssertFalse(item("recheck.mismatch", in: app).exists)
        }
    }

    func testNewKeyMustBeCheckedBeforeReturningToSettings() {
        let app = launch("changed-key")
        checkIntroduction(in: app, reason: "partner", words: ["new code", "ask"])
        capture(app, "change-en")
        XCTAssertFalse(item("settings.status", in: app).exists)
        XCTAssertFalse(item("verify.check", in: app).exists)
        tap("pairQR.scan", in: app)
        visible("pairQR.problem", in: app)
        tap("pairQR.manual", in: app)
        checkComparisonCode(in: app)
        visible("verify.check", in: app)
        visible("change", in: app)
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("verify.check", in: app)
        visible("settings.status", in: app)
        XCTAssertFalse(item("verify.check", in: app).exists)
    }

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

    func testSetupAllowsReadingAboutPrivacyBeforeCreatingKeys() {
        let app = launch("setup")
        visible("setup.next", in: app)
        checkStep(1, in: app)
        XCTAssertFalse(item("setup.create", in: app).exists)
        capture(app, "intro-en")
        tap("setup.privacy", in: app)
        visible("guide.illustration", in: app)
        for topic in ["service", "timing", "location", "support", "copies"] {
            let row = "guide.topic." + topic
            let snapshot = topic == "service" ? "guide-service-en" : nil
            checkDisclosure(row, detail: row + ".detail", in: app, snapshot: snapshot)
        }
        XCTAssertFalse(item("waiting.refresh", in: app).exists)
    }

    func testAnEarlierHistoryRequestDoesNotAskToReplaceMyKey() {
        let app = launch("history")
        visible("settings.status", in: app)
        tap("settings.history", in: app)
        visible("code.shown", in: app)
        XCTAssertFalse(item("startOver", in: app).exists)
        XCTAssertFalse(item("pairQR.show", in: app).exists)
        tap("request.cancelOwn", in: app)
        visible("settings.status", in: app)
    }
}
