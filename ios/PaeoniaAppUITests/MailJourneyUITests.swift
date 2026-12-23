import XCTest

final class MailJourneyUITests: XCTestCase {
    @MainActor
    func testALetterOnItsWayIsChangedFromTheSentList() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let row = sendALetterForTheMorning(in: app)

        row.swipeLeft()
        let change = app.buttons["Change"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        let note = app.textViews["mail.composer.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertEqual(note.value as? String, "I miss you.")
        note.tap()
        note.typeText(" See you Friday.")

        let next = app.buttons["mail.composer.next"]
        next.tap()
        XCTAssertTrue(app.buttons["mail.composer.photo"].waitForExistence(timeout: 5))
        next.tap()
        let save = app.buttons["mail.composer.send"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        // The row shows the new words once the change is saved, a moment after the composer closes.
        let changedRow = NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "mail.mailbox.row", "I miss you. See you Friday."
        )
        let changed = app.buttons.matching(changedRow).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        XCTAssertTrue(changed.label.contains("Arrives"), changed.label)
        XCTAssertEqual(app.buttons.matching(identifier: "mail.mailbox.row").count, 1)
    }

    @MainActor
    func testAnEnvelopeIsKeptBeforeACardAndItsLetterIsSentFromThePhotoStep() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openComposer(in: app)
        let envelope = app.buttons["Open when you can't sleep"]
        XCTAssertTrue(envelope.waitForExistence(timeout: 5))
        envelope.tap()
        let goodNight = app.buttons["mail.template.good_night"]
        XCTAssertTrue(goodNight.waitForExistence(timeout: 5))

        // Leaves before picking a card, and finds the envelope again.
        app.buttons["BackButton"].firstMatch.tap()
        let write = app.buttons["mail.mailbox.write"]
        XCTAssertTrue(write.waitForExistence(timeout: 5))
        write.tap()
        XCTAssertTrue(goodNight.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mail.envelope.picked"].label.contains("Open when you can't sleep"))
        goodNight.tap()

        let next = app.buttons["mail.composer.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let send = app.buttons["mail.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        let row = app.buttons["mail.mailbox.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Open when you can't sleep"), row.label)
        XCTAssertTrue(row.label.contains("hasn't opened it yet"), row.label)
    }

    @MainActor
    private func openComposer(in app: XCUIApplication) {
        let write = app.buttons["home.mail.write"]
        // A folded iPhone Duo has its tabs along the side, where they are no tab bar to XCTest.
        XCTAssertTrue(app.scrollViews.firstMatch.waitForExistence(timeout: 20))
        for _ in 0..<8 where !write.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(write.waitForExistence(timeout: 5))
        write.tap()
    }

    /// Writes a "Miss you" letter for the partner's morning from the Us tab card, and returns its
    /// row in the Sent list.
    @MainActor
    private func sendALetterForTheMorning(in app: XCUIApplication) -> XCUIElement {
        openComposer(in: app)
        let ordinary = app.buttons["mail.envelope.ordinary"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 5))
        ordinary.tap()
        let missYou = app.buttons["mail.template.miss_you"]
        XCTAssertTrue(missYou.waitForExistence(timeout: 5))
        missYou.tap()
        let note = app.textViews["mail.composer.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertEqual(note.value as? String, "I miss you.")
        let next = app.buttons["mail.composer.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(app.buttons["mail.composer.photo"].waitForExistence(timeout: 5))
        next.tap()
        let morning = app.buttons["mail.delivery.morning"]
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        morning.tap()
        XCTAssertTrue(morning.isSelected)
        app.buttons["mail.composer.send"].tap()
        let row = app.buttons["mail.mailbox.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("I miss you."), row.label)
        XCTAssertTrue(row.label.contains("Arrives"), row.label)
        return row
    }
}
