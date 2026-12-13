import XCTest

/// Calls through the real root, with a partner in place of the call service. One starts from a
/// game's toolbar, shrinks to the bubble, follows the person into "Just us", and ends from the
/// bubble with its row in the chat. Another opens "Just us" from the full call, which shrinks to its
/// bubble, and grows the call back from the bubble, and another pulls it in with a swipe from the call
/// screen's right edge. In another the partner calls while the app is
/// open, and the call rings in its pill, opens to the call screen and connects when the person
/// answers. The last picks a topic during a call and locks in an answer in its live round.
final class CallJourneyUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCallFromGameShrinksToBubbleAndEndsInJustUs() throws {
        let app = launch(scenario: "local-flow-call")

        let minimize = startCallFromGame(in: app)
        minimize.tap()
        let bubble = app.descendants(matching: .any)["calls.bubble"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(minimize.waitForNonExistence(timeout: 5))

        // Leave the game for "Just us" while the call goes on in its bubble.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 5), app.debugDescription)
        tabs.buttons.element(boundBy: 1).tap()
        let justUs = app.buttons["chats.coupleChat"]
        XCTAssertTrue(justUs.waitForExistence(timeout: 10), app.debugDescription)
        justUs.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["chat.composer.field"].firstMatch.waitForExistence(timeout: 10),
            app.debugDescription)
        XCTAssertTrue(bubble.exists, app.debugDescription)
        let callRow = app.descendants(matching: .any)["chat.callRow"].firstMatch
        XCTAssertFalse(callRow.exists)
        attach(app, named: "Just us with the call in its bubble")

        let end = app.buttons["calls.bubble.end"]
        XCTAssertTrue(end.isHittable, app.debugDescription)
        end.tap()
        XCTAssertTrue(callRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(bubble.waitForNonExistence(timeout: 10), app.debugDescription)
        attach(app, named: "Just us with the finished call's row")
    }

    /// Message on the call screen shrinks the call to its bubble and slides "Just us" over the app. A
    /// message sent there shows in the chat, a tap on the bubble opens the full call again, and Together in
    /// its top bar opens Together's cards.
    @MainActor
    func testMessageSlidesJustUsOverTheAppAndTheBubbleOpensTheCall() throws {
        let app = launch(scenario: "local-flow-call")

        let minimize = startCallFromGame(in: app)
        let message = app.buttons["calls.openChat"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        message.tap()

        let bubble = app.descendants(matching: .any)["calls.bubble"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(minimize.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["chat.slideOver.back"].waitForExistence(timeout: 10), app.debugDescription)
        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        // An interrupted run can leave this exact draft in the local couple's chat.
        let messageText = "Can you hear the rain?"
        if field.value as? String != messageText {
            field.typeText(messageText)
        }
        XCTAssertEqual(field.value as? String, messageText)
        let send = app.buttons["chat.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        send.tap()
        XCTAssertTrue(app.staticTexts[messageText].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, named: "Just us slid over the app with the call in its bubble")

        bubble.tap()
        XCTAssertTrue(minimize.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["calls.end"].isHittable, app.debugDescription)
        attach(app, named: "The full call opened again from the bubble")

        app.buttons["calls.together"].tap()
        XCTAssertTrue(app.buttons["calls.together.question"].waitForExistence(timeout: 5), app.debugDescription)
        attach(app, named: "Together's cards from the top bar")
        let close = app.buttons["calls.together.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["calls.end"].isHittable)
    }

    /// A swipe in from the full call screen's right edge pulls "Just us" over the app as the call
    /// shrinks to its bubble, as the same swipe does on the app's screens.
    @MainActor
    func testSwipeInFromTheCallScreensRightEdgeSlidesJustUsOver() throws {
        let app = launch(scenario: "local-flow-call")

        let minimize = startCallFromGame(in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.4)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4)))

        let bubble = app.descendants(matching: .any)["calls.bubble"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(minimize.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["chat.slideOver.back"].waitForExistence(timeout: 10), app.debugDescription)
        attach(app, named: "Just us pulled in from the call screen's edge")
    }

    @MainActor
    func testPartnersCallRingsInItsPillAndConnectsFromTheCallScreen() throws {
        let app = launch(scenario: "local-flow-incoming-call")

        let ring = app.descendants(matching: .any)["calls.ring"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["calls.ring.answer"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["calls.ring.decline"].exists, app.debugDescription)
        attach(app, named: "The partner's call ringing in its pill over Us")

        ring.tap()
        let answer = app.buttons["calls.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(ring.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["calls.decline"].exists, app.debugDescription)
        attach(app, named: "Call screen while the partner's call rings")

        answer.tap()
        waitForCallTime(in: app)
        XCTAssertFalse(answer.exists, app.debugDescription)
        app.buttons["calls.end"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["calls.status"].firstMatch.waitForNonExistence(timeout: 10),
            app.debugDescription)
    }

    /// `paeonia://call` opens the ready-to-call screen without dialing, and tapping Call starts
    /// the call through `CallStarter`.
    @MainActor
    func testCallDeepLinkAsksBeforeStartingCall() throws {
        let app = launch(scenario: "local-flow-call", launchLink: "paeonia://call")

        let readyCall = app.buttons["calls.ready.call"]
        XCTAssertTrue(readyCall.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["calls.ready.cancel"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["calls.end"].exists, app.debugDescription)
        attach(app, named: "Ready-to-call screen from paeonia://call")

        readyCall.tap()
        waitForCallTime(in: app)
        XCTAssertFalse(readyCall.exists, app.debugDescription)
        app.buttons["calls.end"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["calls.status"].firstMatch.waitForNonExistence(timeout: 10),
            app.debugDescription)
    }

    /// Together's topic picker opens over the app with the call in its bubble. Travel and places opens a
    /// live round on its first question, and Lock in sends the pick through the answer queue, so this
    /// person's card says it is locked in while Robin is still thinking.
    @MainActor
    func testPickATopicDuringACallAndLockInAnAnswer() throws {
        let app = launch(scenario: "topic-round-picker")

        let travel = app.buttons["topics.card.travel_and_places"]
        XCTAssertTrue(travel.waitForExistence(timeout: 15), app.debugDescription)
        waitUntil(travel, matches: "isEnabled == true")
        XCTAssertTrue(app.descendants(matching: .any)["calls.bubble"].firstMatch.exists, app.debugDescription)
        attach(app, named: "Topic picker over the call's bubble")
        travel.tap()

        let lockIn = app.buttons["topics.round.lockIn"]
        XCTAssertTrue(lockIn.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(lockIn.isEnabled, app.debugDescription)
        app.buttons["By the sea"].tap()
        waitUntil(lockIn, matches: "isEnabled == true")
        lockIn.tap()

        let own = app.descendants(matching: .any)["topics.round.card.own"].firstMatch
        waitUntil(own, matches: "value == 'Locked in'")
        let partner = app.descendants(matching: .any)["topics.round.card.partner"].firstMatch
        XCTAssertEqual(partner.value as? String, "Thinking…", app.debugDescription)
        XCTAssertFalse(lockIn.exists, app.debugDescription)
        attach(app, named: "Locked in while Robin is still thinking")
    }

    @MainActor
    private func waitUntil(_ element: XCUIElement, matches format: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, element.debugDescription)
    }

    @MainActor
    private func launch(scenario: String, launchLink: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        if let launchLink {
            app.launchEnvironment["PAEONIA_LAUNCH_LINK"] = launchLink
        }
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-paeonia-scenario-hide-controls", "YES",
        ]
        app.launch()
        return app
    }

    /// Calls from the game's toolbar and waits on the call screen until the call time runs.
    /// Returns the call screen's minimize button.
    @MainActor
    private func startCallFromGame(in app: XCUIApplication) -> XCUIElement {
        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        let callButton = app.buttons["calls.start"].firstMatch
        XCTAssertTrue(callButton.waitForExistence(timeout: 10), app.debugDescription)
        callButton.tap()
        // A tap opens the call menu, so a stray tap never rings the partner.
        let voiceCall = app.buttons["calls.start.voice"].firstMatch
        XCTAssertTrue(voiceCall.waitForExistence(timeout: 5), app.debugDescription)
        voiceCall.tap()

        let minimize = app.buttons["calls.minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5), app.debugDescription)
        waitForCallTime(in: app)
        return minimize
    }

    /// Waits on the call screen until the call time, such as "0:01", shows, once the partner has
    /// answered and the phones connected.
    @MainActor
    private func waitForCallTime(in app: XCUIApplication) {
        let status = app.descendants(matching: .any)["calls.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        let timer = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label MATCHES %@", ".*\\b[0-9]+:[0-9]{2}\\b.*"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [timer], timeout: 10), .completed, status.debugDescription)
        attach(app, named: "Call screen with the call running")
    }

    @MainActor
    private func attach(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
