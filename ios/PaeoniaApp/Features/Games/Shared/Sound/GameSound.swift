import Foundation

/// The games' sound effects. Each one is a file, or a few numbered variants, named
/// `GameSound<rawValue><n>.caf` in Resources/GameSounds. `ios/Scripts/app-sounds.py`
/// makes them from `ios/Scripts/app-sounds.json`.
nonisolated enum GameSound: String, CaseIterable, Sendable {
    /// A wooden tap for picking something: a tile, a word, a board.
    case tap = "Tap"
    /// Rising chromatic note (G4 to E5) for each letter placed in a row, leading into Chime's F5 release.
    /// Pass the step as `variation`, from 0. Steps past the top note hold it.
    case climb = "Climb"
    /// A tiny click for counting up and for sliding between choices.
    case tick = "Tick"
    /// A turn or a drawing sent off.
    case send = "Send"
    /// Something from the partner arrived, or the partner came into the game.
    case nudge = "Nudge"
    /// The partner left the game. Nudge's notes, falling.
    case leave = "Leave"
    /// The answer is out.
    case chime = "Chime"
    /// Somebody won, or the two of you matched.
    case win = "Win"
    /// A small extra: a speed bonus, a dare word used.
    case bonus = "Bonus"
    /// A draw or a miss. Gentle, because losing to your partner is fine.
    case soft = "Soft"
    /// A guess that was not it, or a move that can't be made.
    case wrong = "Wrong"
    /// A line or a mark placed on the board.
    case mark = "Mark"
    /// A box or a small board claimed.
    case stamp = "Stamp"
    case ludoDieKnock = "LudoDieKnock"
    case ludoDieSettle = "LudoDieSettle"
    case ludoStep = "LudoStep"
    case ludoCapture = "LudoCapture"
    case ludoHome = "LudoHome"
    case connectFourDrop = "ConnectFourDrop"
    /// A fold of paper laid flat.
    case fold = "Fold"
    /// A card flipped over.
    case flip = "Flip"
    /// A sheet of paper drawn out of an envelope.
    case slide = "Slide"
    /// A page turned.
    case page = "Page"
    case piccanteBite = "PiccanteBite"
    case piccanteBurn = "PiccanteBurn"
    case piccanteLift = "PiccanteLift"
    case piccanteSniff = "PiccanteSniff"
    case piccanteHide = "PiccanteHide"
    case piccanteSameOne = "PiccanteSameOne"
    /// One soft heartbeat, for a heart from the partner during a call while Paeonia is in the
    /// background, where the phone can't tap.
    case heartbeat = "Heartbeat"

    /// Uses the shared level for this sound. Intensity is for animation and bounce envelopes.
    /// `variation` picks a variant by index, holding the last one past the end. Nil picks one
    /// at random.
    func play(level: GameSoundLevel? = nil, intensity: Double = 1, variation: Int? = nil) {
        let gain = (level ?? self.level).rawValue * min(max(intensity, 0), 1)
        GameSoundPlayer.shared.play(self, gain: Float(gain), variation: variation)
    }

    /// How often a sound plays its second file instead of its first, for a sound whose two files
    /// are not interchangeable. Nil lets the variants take turns at random.
    /// Nudge's second file is brighter, so right after the first it sounds like a second thing
    /// happened. It plays about one nudge in eight, never twice in a row.
    var rareVariantChance: Double? {
        self == .nudge ? 1.0 / 8 : nil
    }
}
