import Foundation

/// The sets of sounds a person can turn off on their phone, under the You tab, Settings, Sounds.
/// Call sounds belong to neither, because a call needs them.
nonisolated enum SoundGroup: String, CaseIterable, Sendable {
    /// Sounds outside Games, such as a letter opened or a streak flame filling.
    case app
    /// Everything a game plays, including the partner coming and going.
    case game

    var storageKey: String {
        "sounds.\(rawValue).isOn"
    }

    /// On until the person turns it off. Readable from any thread.
    var isOn: Bool {
        UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true
    }
}
