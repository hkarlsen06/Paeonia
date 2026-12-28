import XCTest

/// The couple chat ("Just us") through the real root, with only the chat's remote endpoint
/// replaced: its card is pinned at the top of Chats, it opens the chat, and a sent message
/// comes back to the card as its newest line. A picture from the camera tab reaches the same chat,
/// which then slides over a game in progress.
final class CoupleChatJourneyUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSendingAMessageFromChatsAndFromOverAGameKeepsTheUnfinishedWord() throws {
        let app = try launchApp()

        // With five tabs the system tab bar drops the tabs' identifiers, so Chats is found by its place.
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        tabs.buttons.element(boundBy: 1).tap()

        let card = app.buttons["chats.coupleChat"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(card.label.contains("Just us"))
        card.tap()

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        field.tap()
        field.typeText("Dinner at eight?")
        let send = app.buttons["chat.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        XCTAssertTrue(app.staticTexts["Dinner at eight?"].waitForExistence(timeout: 5))
        attach(app, named: "Just us open with the sent message")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let preview = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "You: Dinner at eight?"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [preview], timeout: 10), .completed, card.debugDescription)

        attach(app, named: "Just us pinned with the newest message")

        sendFromTheCamera(in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let picture = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT label CONTAINS %@", "Dinner at eight?"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [picture], timeout: 10), .completed, card.debugDescription)

        tabs.buttons.element(boundBy: 3).tap()
        sendFromOverAGame(in: app)
    }

    /// Takes a picture in the camera tab, ticks only "Just us", and goes back to Chats. Nothing is
    /// ticked to begin with, so it can't be sent before the person has chosen.
    @MainActor
    private func sendFromTheCamera(in app: XCUIApplication) {
        let tabs = app.tabBars.firstMatch
        tabs.buttons.element(boundBy: 2).tap()
        let shutter = app.descendants(matching: .any)["story.composer.shutter"].firstMatch
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), app.debugDescription)
        shutter.tap()
        let share = app.buttons["story.composer.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10), app.debugDescription)
        share.tap()
        let send = app.buttons["camera.send.send"]
        // The editor takes no touches just after it opens, and the first tap can come that early.
        if !send.waitForExistence(timeout: 2) { share.tap() }
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        app.buttons["camera.send.justUs"].tap()
        attach(app, named: "Send to with Just us ticked")
        send.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), app.debugDescription)
        tabs.buttons.element(boundBy: 1).tap()
    }

    /// A swipe in from the right edge pulls the chat over a game in progress, and its back
    /// button returns to the game as it was, unfinished word included.
    @MainActor
    private func sendFromOverAGame(in app: XCUIApplication) {
        let game = app.buttons["games.hub.mindMeld"]
        XCTAssertTrue(game.waitForExistence(timeout: 10))
        game.tap()
        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        let word = app.textFields["mindMeld.field"]
        XCTAssertTrue(word.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        word.tap()
        word.typeText("CLOUD")

        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.3))
        edge.press(
            forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        field.tap()
        // The composer rises with the keyboard, and a tap on Send while it moves misses.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("See you at the station")
        let send = app.buttons["chat.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "See you at the station"))
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, named: "Just us pulled in over Mind Meld")

        app.buttons["chat.slideOver.back"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(word.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(word.value as? String, "CLOUD")
    }

    @MainActor
    private func launchApp() throws -> XCUIApplication {
        let app = XCUIApplication()
        // A simulator has no camera, so the viewfinder shows this picture instead.
        let picture = FileManager.default.temporaryDirectory.appending(path: "camera.png")
        let size = CGSize(width: 90, height: 160)
        try UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.write(to: picture)
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-game-conversation"
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-paeonia-scenario-hide-controls", "YES",
            "-paeonia-scenario-camera-picture", picture.path,
        ]
        app.launch()
        return app
    }

    @MainActor
    private func attach(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
