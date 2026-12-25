import XCTest

final class PaeoniaAppUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// The person who starts the couple picks the date and makes the first drawing
    /// before there is an account, then signs in, sets up the profile, is asked for the
    /// widget, answers the first question, sees that the drawing is ready on the
    /// paywall, buys, reaches the invite screen with the question answered, and signs out.
    @MainActor
    func testInteractiveLocalFlowStartsACoupleFromWelcomeIntoPairing() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        // English, so the headlines can be checked.
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchWithExtraAccessibilityTools()

        pickTheDateAndDrawBeforeSignIn(app)

        let signInTitle = app.staticTexts["welcome.signIn.title"]
        XCTAssertTrue(signInTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(signInTitle.label, "Ready for your partner")
        XCTAssertTrue(app.buttons["welcome.signIn.back"].exists)

        let appleSignInButton = app.buttons["auth.signIn.apple"]
        XCTAssertTrue(appleSignInButton.waitForExistence(timeout: 5))
        appleSignInButton.tap()

        setUpTheProfileWithAPhoto(app)

        skipTheWidgetAndAnswerTheFirstQuestion(app)

        let purchaseButton = app.buttons["paywall.primaryAction"]
        // The offer shows only after the paywall arrival plays.
        XCTAssertTrue(purchaseButton.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Your drawing is ready"].waitForExistence(timeout: 2))
        purchaseButton.tap()

        XCTAssertTrue(app.buttons["pairing.share"].waitForExistence(timeout: 5))
        let questionRow = app.buttons["inviter.questions"]
        XCTAssertTrue(questionRow.waitForExistence(timeout: 5))
        XCTAssertTrue(questionRow.label.contains("Answered"), questionRow.label)

        signOutFromTheInviteScreen(app)
    }

    /// Signing out ends at the welcome screen, where the way back in is for a returning person.
    @MainActor
    private func signOutFromTheInviteScreen(_ app: XCUIApplication) {
        let signOut = app.buttons["account.footer.signOut"]
        for _ in 0..<8 where !(signOut.exists && signOut.isHittable) { app.swipeUp() }
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        // An alert action shows as a button inside a button with the same identifier.
        let confirm = app.alerts.buttons.matching(identifier: "settings.account.logout.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        let returning = app.buttons["welcome.returning"]
        XCTAssertTrue(returning.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["pairing.share"].exists)
        returning.tap()
        XCTAssertTrue(app.buttons["auth.signIn.apple"].waitForExistence(timeout: 10))
    }

    /// Someone opens their partner's private link before they have an account. The link survives
    /// signing in with an email code and setting up the profile, nothing joins without consent,
    /// and joining needs no purchase.
    @MainActor
    func testOpeningAPrivateLinkSurvivesEmailSignInAndWaitsForConsent() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        app.launchArguments = [
            "-paeonia-scenario-hide-controls", "YES", "-paeonia-test-invite-delivery", "YES", "-sounds.app.isOn", "NO",
            "-accessibility.alwaysShowControls", "YES",
        ]
        // A real link launch exercises the operating system's delivery of the private part.
        // Only a synthetic token is allowed in a UI test log.
        app.open(try Self.syntheticInvitation())
        XCTAssertTrue(app.buttons["welcome.signIn.changeCode"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["pairing.codeEntry.invalid"].exists)
        XCTAssertFalse(app.buttons["pairing.join.accept"].exists)

        signInWithAnEmailCode(app)
        setUpTheProfileWithAPhoto(app)
        let accept = app.buttons["pairing.join.accept"]
        XCTAssertTrue(accept.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["paywall.primaryAction"].exists)
        XCTAssertFalse(app.buttons["pairingCelebration.continue"].exists)
        accept.tap()
        // The button reserves its space while the heart is still moving.
        let start = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        let connection = app.descendants(matching: .any)["pairingCelebration.connection"]
        XCTAssertTrue(connection.label.contains("Robin"), connection.label)
    }

    private static func syntheticInvitation() throws -> URL {
        let expiry = UInt64(Date.now.addingTimeInterval(7 * 86_400).timeIntervalSince1970)
        var data = Data(repeating: 0x66, count: 16)
        data.append(withUnsafeBytes(of: expiry.bigEndian) { Data($0) })
        data.append(Data(repeating: 0xAC, count: 64))
        let token = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try XCTUnwrap(URL(string: "paeonia://connect/01ABCD#pi1.\(token)"))
    }

    /// The address, then the 6-digit code.
    @MainActor
    private func signInWithAnEmailCode(_ app: XCUIApplication) {
        let emailButton = app.buttons["auth.signIn.email"]
        XCTAssertTrue(emailButton.waitForExistence(timeout: 5))
        emailButton.tap()

        let emailField = app.textFields["auth.email.field"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 5))
        emailField.tap()
        emailField.typeText("alex@example.com")
        app.buttons["auth.email.send"].tap()

        // The code field is invisible under its cells and has the keyboard as soon as it shows.
        XCTAssertTrue(app.textFields["auth.email.codeField"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("123456")
    }

    /// Profile setup with a photo from the picker, framed a little closer, and a name.
    @MainActor
    private func setUpTheProfileWithAPhoto(_ app: XCUIApplication) {
        // Setup needs a photo. The system photo picker runs out of process, but its
        // grid still shows up in the app's element tree. Match the grid cells by their
        // identifier, because a looser query finds the app's own placeholder image
        // behind the picker while the picker is still loading.
        let photoButton = app.buttons["auth.onboarding.profilePhoto"]
        XCTAssertTrue(photoButton.waitForExistence(timeout: 10))
        photoButton.tap()
        // Devices with a camera offer a choice. Others go straight to Photos.
        let library = app.buttons["auth.onboarding.photoLibrary"].firstMatch
        if library.waitForExistence(timeout: 2) { library.tap() }
        let firstPhoto = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        // At AX5, Photos places its privacy explanation before the virtualized grid.
        for _ in 0..<12 where !firstPhoto.exists || !firstPhoto.isHittable { app.swipeUp() }
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 5))
        firstPhoto.tap()
        let cropDone = app.buttons["imageCrop.done"]
        XCTAssertTrue(cropDone.waitForExistence(timeout: 5))
        app.buttons["imageCrop.adjustFraming"].tap()
        let zoom = app.steppers["imageCrop.zoom"]
        for _ in 0..<8 where !zoom.exists { app.swipeUp() }
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        let initialZoom = zoom.value as? String
        let increase = zoom.buttons["imageCrop.zoom-Increment"]
        for _ in 0..<5 where !increase.isHittable { app.swipeUp() }
        XCTAssertTrue(increase.isHittable)
        increase.tap()
        XCTAssertNotEqual(zoom.value as? String, initialZoom)
        app.buttons["imageCrop.applyFraming"].tap()
        XCTAssertTrue(cropDone.waitForExistence(timeout: 5))
        cropDone.tap()

        let nameField = app.textFields["auth.onboarding.displayName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        // The keyboard covers the complete button. Its continue key does the same.
        nameField.typeText("Alex\n")
    }

    /// Later is available without waiting for the widget demo, and the first
    /// question offers both a way back to joining and a way to answer later.
    @MainActor
    private func skipTheWidgetAndAnswerTheFirstQuestion(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Add the widget"].waitForExistence(timeout: 5))
        let later = app.buttons["Later"].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 3))
        later.tap()

        let answerNow = app.buttons["Answer now"]
        XCTAssertTrue(answerNow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["inviter.setup.question.later"].exists)
        XCTAssertTrue(app.buttons["inviter.setup.question.join"].exists)
        answerNow.tap()
        let answer = app.descendants(matching: .any)["daily.answer.text"]
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        answer.tap()
        answer.typeText("The voice note from the train.")
        app.buttons["firstDay.questions.continue"].tap()
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 3) { notNow.tap() }
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
    }

    /// Welcome, I'm inviting, the date with its days count, then a drawing that lands
    /// on a picture of a Home Screen above the sign-in buttons.
    @MainActor
    private func pickTheDateAndDrawBeforeSignIn(_ app: XCUIApplication) {
        let startButton = app.buttons["welcome.start"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["welcome.invited"].exists)
        XCTAssertTrue(app.buttons["welcome.returning"].exists)
        startButton.tap()

        // Continue saves the date and plays the days count, which moves on by itself.
        app.pickAStartDate().tap()

        drawAndSend(app)
    }

    /// One stroke on the drawing screen, then Send.
    @MainActor
    private func drawAndSend(_ app: XCUIApplication) {
        let canvas = app.otherElements["widgetDrawing.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)))
        let send = app.buttons["widgetDrawing.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
    }
}
