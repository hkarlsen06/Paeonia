import XCTest

/// The partner's avatar through the real root, with a partner who stays in a game. The pill under
/// the avatar names the game. A tap on the avatar opens its toolbar, and Message slides "Just us" over
/// Us without a switch of tab. A tap on the pill opens the partner's game, where the pill goes away.
final class PresenceJourneyUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAvatarOpensJustUsAndThePillOpensThePartnersGame() throws {
        let app = launch(scenario: "local-flow-presence")

        let avatar = app.descendants(matching: .any)["presence.avatar"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(avatar.label.contains("Mind Meld"), avatar.label)
        let pill = app.buttons["presence.pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pill.label.contains("Mind Meld"), pill.label)
        avatar.tap()

        let message = app.buttons["presence.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, named: "The toolbar open over Us")
        message.tap()

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["chat.slideOver.back"].exists, app.debugDescription)
        attach(app, named: "Just us slid over Us")

        XCTAssertTrue(pill.waitForExistence(timeout: 5), app.debugDescription)
        pill.tap()

        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        XCTAssertTrue(app.textFields["mindMeld.field"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5), app.debugDescription)
        attach(app, named: "Mind Meld opened from the pill")
    }

    @MainActor
    func testPartnerStatusCollapsesToTheToolbarAndCanReopenToJoinTheGame() throws {
        let app = launch(scenario: "local-flow-presence")
        let elements = app.descendants(matching: .any)
        let avatar = elements["presence.avatar"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), app.debugDescription)
        avatar.tap()

        let status = app.buttons["presence.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        status.tap()
        let battery = elements["presence.status.battery"].firstMatch
        XCTAssertTrue(elements["presence.status.clock"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(battery.waitForExistence(timeout: 5), app.debugDescription)

        status.tap()
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["presence.message"].exists, app.debugDescription)

        status.tap()
        let join = app.buttons["presence.status.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 5), app.debugDescription)
        join.tap()

        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        XCTAssertTrue(app.textFields["mindMeld.field"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// In a game, Message opens the game's chat over the board. With that chat open, Message
    /// opens "Just us".
    @MainActor
    func testMessageInAGameOpensItsChatThenJustUs() throws {
        let app = launch(scenario: "local-flow-presence-game-chat")

        let avatar = app.descendants(matching: .any)["presence.avatar"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), app.debugDescription)
        avatar.tap()

        let message = app.buttons["presence.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(message.label.contains("Four in a Row"), message.label)
        message.tap()

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["chat.slideOver.back"].exists, app.debugDescription)
        attach(app, named: "The game's chat over the board")

        avatar.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(message.label.contains("Just us"), message.label)
        message.tap()

        XCTAssertTrue(app.buttons["chat.slideOver.back"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        attach(app, named: "Just us slid over the game")
    }

    @MainActor
    private func launch(scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-paeonia-scenario-hide-controls", "YES",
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
