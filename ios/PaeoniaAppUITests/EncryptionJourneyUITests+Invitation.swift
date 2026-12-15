import XCTest

extension EncryptionJourneyUITests {
    func testACoupleCanFinishTheirPrivateInviteWithoutSeeingCodes() {
        let app = launch("invite", norwegian: true, compact: true)
        visible("invite.waiting", in: app)
        visible("awaiting.refresh", in: app)
        checkRefreshContext("awaiting.refresh", includes: "invitasjonen", in: app)
        checkNoCodeRequest(in: app)
        capture(app, "automatic-nb")
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
        XCTAssertTrue(item("settings.status", in: app).label.localizedCaseInsensitiveContains("invitasjon"))
        checkNoCodeRequest(in: app)
        capture(app, "automatic-done-nb")
        tap("settings.pairCode", in: app)
        visible("code.shown", in: app)
    }

    func testAnInviteeCanShowTheirCodeOnlyIfAsked() {
        let app = launch("joining")
        visible("invite.waiting", in: app)
        checkRefreshContext("awaiting.refresh", includes: "check the invite", in: app)
        checkNoCodeRequest(in: app)
        capture(app, "automatic-en")
        tap("invite.help", in: app)
        visible("awaiting.show", in: app)
        XCTAssertFalse(item("invite.manual", in: app).exists)
        tap("awaiting.show", in: app)
        visible("code.shown", in: app)
        XCTAssertFalse(item("code.field", in: app).exists)
        tap("awaiting.show", in: app)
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
        checkIntroduction(in: app, reason: "paired", words: ["linked", "invite", "right person"])
        tap("invite.cancel", in: app)
        XCTAssertTrue(item("invite.cancel", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(item("settings.status", in: app).exists)
        tap("awaiting.refresh", in: app)
        visible("settings.status", in: app)
    }

    func testOnlyOneCodeIsNeededWhenTheOtherPhoneAlreadyRecognizesMine() {
        let app = launch("one-code", norwegian: true, compact: true)
        visible("verify.intro.partner", in: app)
        checkStep(1, in: app, norwegian: true)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("code.field", in: app).exists)
        capture(app, "one-code-nb")
        tap("verify.continue", in: app)
        visible("code.field", in: app)
        checkStep(2, in: app, norwegian: true)
        XCTAssertFalse(item("verify.show", in: app).exists)
        XCTAssertFalse(item("code.shown", in: app).exists)
        XCTAssertFalse(item("verify.check", in: app).isEnabled)
        tap("verify.back", in: app)
        visible("verify.continue", in: app)
        tap("verify.continue", in: app)
        tap("code.field", in: app)
        item("code.field", in: app).typeText("6EAB146AAD5B07D41696CAC2C4CA8DF0\n")
        tap("verify.check", in: app)
        visible("settings.status", in: app)
    }

    private func checkNoCodeRequest(in app: XCUIApplication) {
        for id in ["progress", "invite.manual", "verify.continue", "verify.check", "code.shown", "code.field"] {
            XCTAssertFalse(item(id, in: app).exists, id)
        }
    }
}
