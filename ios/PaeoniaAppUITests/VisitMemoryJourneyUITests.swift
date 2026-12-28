import XCTest

/// The Us tab's card after a visit, in the paired local flow: it opens the new-memory steps,
/// which end on the visit's first day and place. Saving a photo from the visit opens the memory
/// in the Memories tab, and back on the Us tab the card is gone.
final class VisitMemoryJourneyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSavingAPhotoFromTheVisitCardOpensTheMemoryAndHidesTheCard() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        // English, so the date and the button names can be checked.
        app.launchArguments += [
            "-paeonia-scenario-visit-ended", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
        app.launch()

        let card = app.buttons["home.visitMemory.card"]
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        scrollUntilHittable(card, in: app)
        card.tap()

        // The system photo picker runs out of process, and its grid shows in the app's tree.
        let library = app.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        // The shared simulator's newest item can be a video.
        let firstPhoto = app.images.matching(identifier: "PXGGridLayout-Info")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Photo")).firstMatch
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 10))
        firstPhoto.tap()
        let add = app.buttons["Add"]
        if add.waitForExistence(timeout: 3) { add.tap() }
        XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 10))
        let next = app.buttons["memories.editor.next"].firstMatch
        next.tap()

        XCTAssertTrue(app.textViews["memories.editor.title"].waitForExistence(timeout: 5)
            || app.textFields["memories.editor.title"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("Rainy Bergen")
        next.tap()

        let save = app.buttons["memories.editor.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        checkVisitDayAndPlace(in: app)
        save.tap()

        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["memories.detail.menu"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(labelled: "Rainy Bergen", in: app).exists)
        let selected = NSPredicate(format: "isSelected == true")
        expectation(for: selected, evaluatedWith: app.buttons["mainTab.memories"])
        waitForExpectations(timeout: 5)

        app.buttons["mainTab.us"].tap()
        XCTAssertTrue(app.buttons["mainTab.us"].waitForExistence(timeout: 5))
        XCTAssertTrue(card.waitForNonExistence(timeout: 10))
    }

    /// The visit started five days ago, at Bryggen. The photo is older and doesn't change that.
    @MainActor
    private func checkVisitDayAndPlace(in app: XCUIApplication) {
        let firstDay = Calendar.current.date(byAdding: .day, value: -5, to: Date()) ?? Date()
        let date = firstDay.formatted(.dateTime.month(.wide).day().locale(Locale(identifier: "en_US")))
        let day = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ENDSWITH %@ AND isSelected == true", date)).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5), date)
        // The card behind the sheet also names the place.
        let editor = app.scrollViews.containing(.staticText, identifier: "memories.editor.place")
        XCTAssertTrue(editor.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Bryggen")).firstMatch.exists)
    }

    @MainActor
    private func element(labelled text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
}
