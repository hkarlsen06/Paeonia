import XCTest

extension XCUIApplication {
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
