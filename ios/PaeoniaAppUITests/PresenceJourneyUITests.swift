import XCTest

/// Join from a live activity change or the avatar's status card through the real root.
final class PresenceJourneyUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAvatarOpensJustUsAndTheCardStillOpensThePartnersGame() throws {
        let app = launch(scenario: "local-flow-presence")

        let avatar = app.descendants(matching: .any)["presence.avatar"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(avatar.label.contains("Mind Meld"), avatar.label)
        let pill = app.buttons["presence.pill"]
        XCTAssertFalse(pill.exists, app.debugDescription)
        XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        avatar.tap()

        let message = app.buttons["presence.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        attach(app, named: "The status card open over Us")
        message.tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5), app.debugDescription)

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["chat.slideOver.back"].exists, app.debugDescription)
        attach(app, named: "Just us slid over Us")

        XCTAssertFalse(pill.exists, app.debugDescription)
        avatar.tap()
        let join = app.buttons["presence.status.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 5), app.debugDescription)
        join.tap()

        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        XCTAssertTrue(app.textFields["mindMeld.field"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5), app.debugDescription)
        attach(app, named: "Mind Meld opened from the status card over Just us")
    }

    @MainActor
    func testTapTheBriefActivityToJoinTheGame() {
        let app = launch(scenario: "local-flow-presence-activity")
        let pill = app.buttons["presence.pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(pill.label.contains("Mind Meld"), pill.label)
        pill.tap()
        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        XCTAssertTrue(app.textFields["mindMeld.field"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testOneTapOpensPartnerStatusAndAnotherClosesItBeforeJoiningTheGame() throws {
        let app = launch(scenario: "local-flow-presence-activity")
        let elements = app.descendants(matching: .any)
        let avatar = elements["presence.avatar"].firstMatch
        let pill = app.buttons["presence.pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(avatar.label.contains("Mind Meld"), avatar.label)
        XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 30), app.debugDescription)
        avatar.tap()

        XCTAssertTrue(app.buttons["presence.message"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["presence.call"].exists, app.debugDescription)
        let battery = elements["presence.status.battery"].firstMatch
        XCTAssertTrue(elements["presence.status.clock"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(battery.waitForExistence(timeout: 5), app.debugDescription)

        avatar.tap()
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["presence.message"].exists, app.debugDescription)

        avatar.tap()
        let join = app.buttons["presence.status.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 5), app.debugDescription)
        join.tap()

        let tutorial = app.buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        XCTAssertTrue(app.textFields["mindMeld.field"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testMapStatusBringsOutTheTuckedAvatarAndInfoShowsWhenTheLocationWasRecorded() {
        let app = launch(scenario: "local-flow-map-status")
        let elements = app.descendants(matching: .any)
        let avatar = elements["presence.avatar"].firstMatch
        let tab = elements["presence.tab"].firstMatch
        let status = elements["home.partnerStatus"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(status.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        status.tap()

        let battery = elements["presence.status.battery"].firstMatch
        XCTAssertTrue(battery.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(tab.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["presence.call"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["presence.message"].exists, app.debugDescription)
        app.buttons["presence.status.details"].tap()

        let close = app.buttons["partnerStatus.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(elements["partnerStatus.location"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(battery.waitForNonExistence(timeout: 5), app.debugDescription)
        close.tap()
        XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
    }

    @MainActor
    func testNoticeStaysCompactUntilTheAvatarIsTapped() throws {
        let app = launch(scenario: "presence-message")
        let elements = app.descendants(matching: .any)
        let notice = elements["presence.notice"].firstMatch
        let clock = elements["presence.status.clock"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 30), app.debugDescription)
        let avatar = elements["presence.avatar"].firstMatch
        XCTAssertLessThanOrEqual(notice.frame.height, avatar.frame.height + 1)
        XCTAssertTrue(notice.label.contains("pasta"), notice.label)
        XCTAssertFalse(clock.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["presence.call"].exists, app.debugDescription)

        avatar.tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// In a game, Message opens the game's chat over the board. With that chat open, Message
    /// opens "Just us".
    @MainActor
    func testMessageInAGameOpensItsChatThenJustUs() throws {
        let app = launch(scenario: "local-flow-presence-game-chat")
        app.enterFourInARow()

        let avatar = app.descendants(matching: .any)["presence.avatar"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), app.debugDescription)
        // The overlay publishes its elements as it slides in from outside the window.
        XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        avatar.tap()

        let message = app.buttons["presence.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(message.label.contains("Four in a Row"), message.label)
        message.tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5), app.debugDescription)

        let field = app.descendants(matching: .any)["chat.composer.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["chat.slideOver.back"].exists, app.debugDescription)
        XCTAssertFalse(avatar.frame.intersects(field.frame))
        attach(app, named: "The game's chat over the board")

        XCTAssertTrue(avatar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        avatar.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(message.label.contains("Just us"), message.label)
        message.tap()

        XCTAssertTrue(app.buttons["chat.slideOver.back"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Just us"].exists, app.debugDescription)
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(avatar.frame.intersects(field.frame))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(avatar.frame.intersects(field.frame))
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
