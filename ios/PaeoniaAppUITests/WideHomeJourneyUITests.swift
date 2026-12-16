#if targetEnvironment(simulator)
import XCTest

/// The wide iPad puts the call menu in the navigation bar beside the floating tabs.
/// A layout loop there used to freeze the whole screen before the first tap.
@MainActor
final class WideHomeJourneyUITests: XCTestCase {
    func testCallMenuAndNavigationAfterOpeningUs() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        continueAfterFailure = false
        let orientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = orientation.isLandscape ? orientation : .portrait }
        XCUIDevice.shared.orientation = isPad ? .landscapeRight : .portrait

        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-paired"
        app.launchArguments = [
            "-AppleLanguages", "(nb)", "-AppleLocale", "nb_NO",
            "-sounds.app.isOn", "NO", "-paeonia-scenario-hide-controls", "YES",
        ]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.mainTabButton(.us).waitForExistence(timeout: 15))
        let frame = app.windows.firstMatch.frame
        XCTAssertEqual(frame.width > frame.height, isPad)

        let call = app.buttons["calls.start"].firstMatch
        XCTAssertTrue(call.waitForExistence(timeout: 5))
        call.tap()
        let voice = app.buttons["calls.start.voice"].firstMatch
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["calls.start.video"].firstMatch.exists)
        // Tap away from the menu without placing a call.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)).tap()
        XCTAssertTrue(voice.waitForNonExistence(timeout: 5))

        for tab in [PaeoniaUITestTab.games, .questions, .us, .settings] {
            let button = app.mainTabButton(tab)
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 5))
        }
        let row = app.buttons["settings.profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["settings.account.logout"].waitForExistence(timeout: 5))
    }
}
#endif
