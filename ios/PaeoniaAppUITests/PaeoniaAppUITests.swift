import XCTest

final class PaeoniaAppUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testQuestionsScenarioLaunchesWithoutAccountSetup() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "questions"
        app.launch()

        // The native tab bar can lose its item identifiers when it rebuilds.
        // Check the selected tab and its actual content in either language.
        let chats = app.tabBars.firstMatch.buttons.element(boundBy: 1)
        XCTAssertTrue(chats.waitForExistence(timeout: 10))
        XCTAssertTrue(chats.isSelected)
        XCTAssertTrue(app.buttons["chats.coupleChat"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPaywallScenarioUsesTheCompleteProductionSurface() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "paywall-standard"
        app.launch()

        let privacyLink = app.links["legal.privacy"]
        for _ in 0..<6 where !privacyLink.exists {
            app.swipeUp()
        }

        XCTAssertTrue(privacyLink.waitForExistence(timeout: 2))
        XCTAssertTrue(app.links["legal.terms"].exists)
    }

    /// The person who starts the couple picks the date and makes the first drawing
    /// before there is an account, then signs in, sets up the profile, is asked for the
    /// widget, answers the first question, sees that the drawing is ready on the
    /// paywall, and reaches the invite screen with the question answered.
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
    }

    @MainActor
    func testPastedPrivateInvitationWaitsForApprovalAfterSignIn() throws {
        try joinFromPastedInvitation(partnerHasName: true)
    }

    @MainActor
    func testPrivateInvitationPlaysTheIntroWithoutAPartnerName() throws {
        try joinFromPastedInvitation(partnerHasName: false)
    }

    @MainActor
    private func joinFromPastedInvitation(partnerHasName: Bool) throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        app.launchArguments = ["-paeonia-scenario-hide-controls", "YES", "-sounds.app.isOn", "NO"]
        if !partnerHasName { app.launchArguments.append("-paeonia-scenario-unnamed-partner") }
        // A synthetic invitation for the local flow. The app handles the paste
        // and keeps the reference while the person signs in.
        let url = try PairingInviteRecoveryUITests.syntheticURL()
        UIPasteboard.general.string = "Paeonia\n\(url.absoluteString)\nhttps://apps.apple.com/app/id6779833892"
        defer { UIPasteboard.general.items = [] }
        app.launchWithExtraAccessibilityTools()
        let invited = app.buttons["welcome.invited"]
        XCTAssertTrue(invited.waitForExistence(timeout: 10))
        invited.tap()
        let paste = app.buttons["pairing.codeEntry.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        app.buttons["pairing.codeEntry.submit"].tap()
        XCTAssertTrue(app.buttons["welcome.signIn.changeCode"].waitForExistence(timeout: 5))
        app.buttons["auth.signIn.apple"].tap()
        setUpTheProfileWithAPhoto(app)
        let accept = app.buttons["pairing.join.accept"]
        XCTAssertTrue(accept.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["paywall.primaryAction"].exists)
        XCTAssertFalse(app.buttons["pairingCelebration.continue"].exists)
        accept.tap()
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertTrue(app.buttons["pairingCelebration.intro"].waitForExistence(timeout: 8))
        }
        // The button reserves its space while the heart is still moving.
        let start = app.buttons["pairingCelebration.continue"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        XCTAssertFalse(app.buttons["pairingCelebration.intro"].exists)
        let connection = app.descendants(matching: .any)["pairingCelebration.connection"]
        XCTAssertTrue(connection.exists)
        XCTAssertTrue(connection.label.contains(partnerHasName ? "Robin" : "Partner"), connection.label)
    }

    /// Email sign-in: the address, then the 6-digit code, then profile setup.
    @MainActor
    func testEmailCodeSignInReachesProfileSetup() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        signInWithAnEmailCodeAsReturning(app)

        XCTAssertTrue(app.textFields["auth.onboarding.displayName"].waitForExistence(timeout: 10))
    }

    /// Someone who taps "I already have an account" but has none gets a new account, and
    /// makes the first drawing after profile setup, then the widget and the first
    /// question, before the paywall.
    @MainActor
    func testNewAccountThroughIAlreadyHaveAnAccountDrawsBeforeThePaywall() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-fresh"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        // The framing step uses the optional zoom stepper.
        app.launchWithExtraAccessibilityTools()

        signInWithAnEmailCodeAsReturning(app)
        setUpTheProfileWithAPhoto(app)

        drawAndSend(app)
        let landedContinue = app.buttons["inviterSetup.landed.continue"]
        XCTAssertTrue(landedContinue.waitForExistence(timeout: 5))
        // It turns on once the drawing has landed.
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == true"), object: landedContinue
        )
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed)
        landedContinue.tap()

        skipTheWidgetAndAnswerTheFirstQuestion(app)

        // The offer shows only after the paywall arrival plays.
        XCTAssertTrue(app.buttons["paywall.primaryAction"].waitForExistence(timeout: 10))
    }

    /// "I already have an account", then the address and the 6-digit code.
    @MainActor
    private func signInWithAnEmailCodeAsReturning(_ app: XCUIApplication) {
        let returning = app.buttons["welcome.returning"]
        XCTAssertTrue(returning.waitForExistence(timeout: 8))
        returning.tap()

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
        let continueDate = app.buttons["welcome.startDate.continue"]
        XCTAssertTrue(continueDate.waitForExistence(timeout: 5))
        continueDate.tap()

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

    @MainActor
    func testCatalogOpensAScenarioAndReturnsToTheSamePlace() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-paeonia-scenarios"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Developer Scenarios"].waitForExistence(timeout: 5))

        // Searching avoids swiping, which can leave the row under the bottom search bar.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("question-answer-flow")

        let row = app.descendants(matching: .any)["developer.scenario.question-answer-flow"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let returnButton = app.buttons["developer.scenario.return"]
        XCTAssertTrue(returnButton.waitForExistence(timeout: 5))
        returnButton.tap()

        // The catalog stays behind the scenario, so the search and its result are still there.
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "question-answer-flow")
    }

    @MainActor
    func testEveryDeveloperScenarioOpens() throws {
        // Querying every transient screen makes XCTest wait for a stable snapshot
        // while the app is already presenting the next one. Inspect the final screen.
        executionTimeAllowance = 480
        let finished = XCTDarwinNotificationExpectation(notificationName: "no.paeonia.app.developerTour.complete")
        let app = XCUIApplication()
        app.launchArguments = ["-paeonia-scenario-tour"]
        app.launch()

        guard XCTWaiter.wait(for: [finished], timeout: 360) == .completed else {
            let step = app.staticTexts["developer.scenario.tour.current"]
            return XCTFail(step.exists ? step.label : app.debugDescription)
        }
        XCTAssertTrue(app.staticTexts["developer.scenario.tour.done"].waitForExistence(timeout: 5))
    }
}
