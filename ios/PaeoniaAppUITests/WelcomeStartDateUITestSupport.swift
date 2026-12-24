import XCTest

extension XCUIApplication {
    /// Swipes the calendar on the start date step to last month, picks the first and returns
    /// Continue, which stays off until a day is picked. That day can be picked on any date, and
    /// its row is clear of the buttons at every text size.
    @MainActor
    func pickAStartDate() -> XCUIElement {
        let continueDate = buttons["welcome.startDate.continue"]
        XCTAssertTrue(continueDate.waitForExistence(timeout: 5))
        XCTAssertFalse(continueDate.isEnabled, "Continue must wait for a day, or one tap saves today")

        // A swipe right anywhere else on the step goes back to the welcome screen.
        let month = buttons["DatePicker.Show"].firstMatch
        let thisMonth = month.value as? String
        let days = collectionViews.firstMatch
        days.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1))
            .press(forDuration: 0.05, thenDragTo: days.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.1)))
        XCTAssertFalse(
            buttons["welcome.start"].waitForExistence(timeout: 2), "Swiping to an earlier month must not close the step"
        )
        XCTAssertNotEqual(month.value as? String, thisMonth)

        let day = buttons.containing(.staticText, identifier: "1").firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        XCTAssertTrue(continueDate.isEnabled)
        return continueDate
    }
}
