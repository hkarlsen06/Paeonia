import Foundation

nonisolated extension RemoteMindMeldGame {
    /// Every word said in the revealed rounds, by both partners, keyed by match
    /// key. A key holds the first word said with it.
    var usedWords: [String: String] {
        var used: [String: String] = [:]
        for round in rounds where round.state == .revealed {
            for word in [round.myWord, round.partnerWord].compactMap(\.self) {
                let key = MindMeldWord.matchKey(word)
                if !key.isEmpty, used[key] == nil {
                    used[key] = word
                }
            }
        }
        return used
    }
}
