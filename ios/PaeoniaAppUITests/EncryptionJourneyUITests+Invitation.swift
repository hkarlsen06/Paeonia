import XCTest

extension EncryptionJourneyUITests {
    func testShowingAReferenceCodeInSettingsCanFinishOnThisDevice() {
        let app = launch("invite", norwegian: true)
        tap("awaiting.refresh", in: app)
        tap("settings.pairCode", in: app)
        checkStep(1, in: app, norwegian: true)
        capture(app, "recheck-options-nb")
        tap("pairQR.show", in: app)
        visible("pairQR.image", in: app)
        checkStep(2, in: app, norwegian: true)
        XCTAssertFalse(item("verify.check", in: app).exists)
        capture(app, "recheck-display-nb")
        tap("recheck.done", in: app)
        XCTAssertTrue(item("pairQR.image", in: app).waitForNonExistence(timeout: 4))
        visible("settings.status", in: app)
    }

    func testACoupleCanFinishTheirPrivateInviteWithoutSeeingCodes() {
        let app = launch("invite", norwegian: true, compact: true)
        visible("invite.waiting", in: app)
        visible("awaiting.refresh", in: app)
        checkRefreshContext("awaiting.refresh", includes: "Be partneren din åpne Paeonia", in: app)
        checkNoCodeRequest(in: app)
        capture(app, "automatic-nb")
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
        XCTAssertTrue(item("settings.status", in: app).label.localizedCaseInsensitiveContains("invitasjon"))
        checkNoCodeRequest(in: app)
        capture(app, "automatic-done-nb")
        tap("settings.pairCode", in: app)
        visible("verify.call", in: app)
        checkStep(1, in: app, norwegian: true)
        XCTAssertFalse(item("code.shown", in: app).exists)
        tap("verify.call", in: app)
        checkComparisonCode(in: app, norwegian: true)
    }

    func testAnInviteeCanShowTheirCodeOnlyIfAsked() {
        let app = launch("joining")
        visible("invite.waiting", in: app)
        checkRefreshContext("awaiting.refresh", includes: "Ask your partner to open Paeonia", in: app)
        checkNoCodeRequest(in: app)
        capture(app, "automatic-en")
        tap("invite.help", in: app)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("invite.manual", in: app).exists)
        tap("awaiting.show", in: app)
        visible("code.shown", in: app)
        visible("pairQR.image", in: app)
        XCTAssertFalse(item("code.field", in: app).exists)
        tap("invite.help", in: app)
        XCTAssertTrue(item("pairQR.image", in: app).waitForNonExistence(timeout: 3))
        tap("invite.help", in: app)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("code.shown", in: app).exists)
        tap("awaiting.show", in: app)
        visible("pairQR.image", in: app)
        tap("awaiting.show", in: app)
        XCTAssertTrue(item("pairQR.image", in: app).waitForNonExistence(timeout: 3))
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
        XCTAssertTrue(item("settings.status", in: app).label.localizedCaseInsensitiveContains("invite"))
        capture(app, "automatic-done-en")
    }

    func testSenderCanBackOutOfManualCheckingWhilePhonesConnect() {
        let app = launch("invite")
        visible("invite.waiting", in: app)
        tap("invite.help", in: app)
        tap("invite.manual", in: app)
        checkIntroduction(in: app, reason: "paired", words: ["invite", "right person"])
        tap("invite.cancel", in: app)
        XCTAssertTrue(item("invite.cancel", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
    }

    func testOnlyOneCodeIsNeededWhenTheOtherPhoneAlreadyRecognizesMine() {
        let app = launch("one-code", norwegian: true, compact: true)
        checkIntroduction(in: app, reason: "partner", words: ["partneren", "ny kode"], norwegian: true)
        capture(app, "one-code-nb")
        tap("verify.call", in: app)
        let code = checkComparisonCode(in: app, norwegian: true)
        XCTAssertFalse(item("pairQR.show", in: app).exists)
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("verify.back", in: app)
        checkIntroduction(in: app, reason: "partner", words: ["partneren", "ny kode"], norwegian: true)
        tap("verify.call", in: app)
        XCTAssertEqual(checkComparisonCode(in: app, norwegian: true), code)
        tap("verify.check", in: app)
        visible("settings.status", in: app)
        XCTAssertFalse(item("awaiting.show", in: app).exists)
    }

    private func checkNoCodeRequest(in app: XCUIApplication) {
        let codes = ["code.shown", "code.field", "pairQR.scan", "pairQR.show", "pairQR.image"]
        for id in ["progress", "invite.manual", "verify.call", "verify.check"] + codes {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
    }
}
