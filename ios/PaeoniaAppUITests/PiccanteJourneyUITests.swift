import XCTest

final class PiccanteJourneyUITests: XCTestCase {
    @MainActor func testSniffActsOnThePickedChocolateAndKeepsItSelected() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-paeonia-scenario", "piccante-biting", "-paeonia-scenario-hide-controls", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-paeonia.games.tutorialShown.v1.piccante", "YES",
        ]
        app.launch()
        let own = app.buttons["piccante.tile.12"]
        XCTAssertTrue(own.waitForExistence(timeout: 10))
        own.tap()
        let sniff = app.buttons["piccante.sniff"]
        if !sniff.isHittable { app.swipeUp() }
        XCTAssertTrue(sniff.waitForExistence(timeout: 5))
        XCTAssertFalse(sniff.isEnabled)
        let tile = app.buttons["piccante.tile.6"]
        if !tile.isHittable { app.swipeDown() }
        tile.tap()
        if !sniff.isHittable { app.swipeUp() }
        XCTAssertTrue(sniff.isEnabled)
        sniff.tap()
        XCTAssertTrue(app.descendants(matching: .any)["piccante.sniff.answer"].waitForExistence(timeout: 5))
        XCTAssertFalse(sniff.exists)
        if !tile.isHittable { app.swipeDown() }
        XCTAssertTrue(tile.isSelected)
        app.terminate()
    }

    @MainActor func testSniffWorksInsideBoardControls() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-paeonia-scenario", "piccante-biting", "-paeonia-scenario-hide-controls", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-paeonia.games.tutorialShown.v1.piccante", "YES",
        ]
        app.launchWithExtraAccessibilityTools()
        let controls = app.buttons["piccante.controls.open"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        if !controls.isHittable { app.swipeUp() }
        controls.tap()
        let tile = app.buttons["piccante.controls.tile.8"]
        for _ in 0..<4 where !(tile.exists && tile.isHittable) { app.swipeDown() }
        XCTAssertTrue(tile.isHittable)
        tile.tap()
        let sniff = app.buttons["piccante.controls.sniff"]
        for _ in 0..<4 where !sniff.isHittable { app.swipeUp() }
        XCTAssertTrue(sniff.isEnabled)
        sniff.tap()
        XCTAssertTrue(app.descendants(matching: .any)["piccante.controls.sniff"].waitForNonExistence(timeout: 5))
        app.terminate()
    }
}
