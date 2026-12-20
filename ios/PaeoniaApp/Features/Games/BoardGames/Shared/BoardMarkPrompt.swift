import Foundation

/// Whether this phone has asked for a mark before a board game. It asks once per
/// phone, like the games' first-time cards, so a skipped mark is not asked for again.
struct BoardMarkPrompt {
    let wasShown: () -> Bool
    let recordShown: () -> Void

    static let standard = BoardMarkPrompt(
        wasShown: { UserDefaults.standard.bool(forKey: key) },
        recordShown: { UserDefaults.standard.set(true, forKey: key) }
    )

    /// Forgotten when the app quits. For tests, previews and builds without a server.
    static func inMemory(shown: Bool = false) -> BoardMarkPrompt {
        let flag = Flag(isSet: shown)
        return BoardMarkPrompt(wasShown: { flag.isSet }, recordShown: { flag.isSet = true })
    }

    private static let key = "paeonia.games.markPromptShown.v1"

    private final class Flag {
        var isSet: Bool

        init(isSet: Bool) {
            self.isSet = isSet
        }
    }
}
