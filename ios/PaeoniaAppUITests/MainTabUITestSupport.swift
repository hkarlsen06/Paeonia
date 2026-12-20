import XCTest

extension XCUIApplication {
    /// The local flows start at the first board game. Leaving the optional
    /// mark for later opens the board, where the tutorial can still appear.
    @MainActor
    func enterFourInARow() {
        let cancel = buttons["boardGames.mark.cancel"]
        if cancel.waitForExistence(timeout: 10) { cancel.tap() }
        let tutorial = buttons["games.tutorial.next"]
        for _ in 0..<3 where tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
    }

    /// iPad exposes the floating tabs as named buttons outside a tab bar.
    /// The compact five-tab bar can drop those identifiers, but keeps their order.
    @MainActor
    func mainTabButton(_ tab: PaeoniaUITestTab) -> XCUIElement {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return buttons.matching(identifier: "mainTab.\(tab)").firstMatch
        }
        return tabBars.firstMatch.buttons.element(boundBy: tab.rawValue)
    }
}

enum PaeoniaUITestTab: Int {
    case us, questions, games, memories, settings
}
