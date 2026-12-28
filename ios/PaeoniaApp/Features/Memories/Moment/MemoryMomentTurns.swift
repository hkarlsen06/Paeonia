import Foundation

/// The three ways a memory the person has just saved arrives on its screen. They take turns in this order.
nonisolated enum MemoryMomentStyle: String, CaseIterable, Sendable {
    /// The photo comes up out of its paper from both sides, in the two colors of the couple's flower.
    case develop
    /// The photo rises out of the form as a print, is laid on the memory's screen and grows into its photo there.
    case print
    /// The form is a page in their album, and turns over to the memory.
    case page
}

/// Whose turn it is, so the same style never plays twice in a row. This phone keeps only which style played
/// last, nothing about the memory, and forgets it when the person signs out.
nonisolated struct MemoryMomentTurns {
    private static let key = "paeonia.memories.lastMoment.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var next: MemoryMomentStyle {
        let styles = MemoryMomentStyle.allCases
        guard let last = defaults.string(forKey: Self.key).flatMap(MemoryMomentStyle.init(rawValue:)),
              let index = styles.firstIndex(of: last) else { return styles[0] }
        return styles[(index + 1) % styles.count]
    }

    /// Call it as `style` starts to play, so a style nobody saw keeps its turn.
    func played(_ style: MemoryMomentStyle) {
        defaults.set(style.rawValue, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
