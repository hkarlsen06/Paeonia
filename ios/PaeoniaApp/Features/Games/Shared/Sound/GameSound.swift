import Foundation

/// The app's sound effects, made for the games first. Each one is a file, or a few numbered variants, named
/// `GameSound<rawValue><n>.caf` in Resources/GameSounds. `ios/Scripts/app-sounds.py`
/// makes them from `ios/Scripts/app-sounds.json`.
nonisolated enum GameSound: String, CaseIterable, Sendable {
    /// A wooden tap for picking something: a tile, a word, a board.
    case tap = "Tap"
    /// Rising chromatic note (G4 to E5) for each step of a climb, leading into Chime's F5 release: a letter
    /// placed in a row, or the streak flame filling. Pass `climbStep(_:of:)` as `variation`.
    case climb = "Climb"
    /// A tiny click for counting up and for sliding between choices.
    case tick = "Tick"
    /// A turn or a drawing sent off.
    case send = "Send"
    /// Something from the partner arrived, or the partner came into the game.
    case nudge = "Nudge"
    /// A lift from Nudge: Nudge's notes a whole step higher over the same F, ending on the major
    /// third. It only makes sense heard as a step up from Nudge, so it means something built up
    /// from the nudges before it, and it never stands in for Nudge. Nothing plays it yet.
    case uplift = "Uplift"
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
    case piccanteSniff = "PiccanteSniff"
    case piccanteHide = "PiccanteHide"
    case piccanteSameOne = "PiccanteSameOne"
    /// One soft heartbeat, for a heart from the partner during a call while Paeonia is in the
    /// background, where the phone can't tap.
    case heartbeat = "Heartbeat"
    /// A screen wave: a drawing or a story sent off. `PaeoniaScreenWaveHost` plays it with the wave,
    /// and its release is `PaeoniaScreenWaveHost.soundRelease` seconds in.
    case wave = "Wave"
    /// The paywall arrival's score. `ios/Scripts/arrival-sound.py` places its notes on
    /// `PaywallArrivalScore`'s beats.
    case arrival = "Arrival"

    /// Uses the shared level for this sound. Intensity is for animation and bounce envelopes.
    /// `variation` picks a variant by index, holding the last one past the end. Nil picks one
    /// at random. `from` starts that many seconds into the file. Code outside Features/Games
    /// passes `in: .app` (`scripts/check-repo-rules.mjs`).
    func play(
        in group: SoundGroup = .game,
        level: GameSoundLevel? = nil,
        intensity: Double = 1,
        variation: Int? = nil,
        from offset: TimeInterval = 0
    ) {
        guard group.isOn else { return }
        let gain = (level ?? self.level).rawValue * min(max(intensity, 0), 1)
        GameSoundPlayer.shared.play(self, gain: Float(gain), variation: variation, from: offset)
    }

    /// The `climb` variation for note `index` of `count`, aligned to the end so the last note lands on the
    /// leading tone (E5) right before Chime resolves it. Notes before the bottom of the climb hold G4.
    static func climbStep(_ index: Int, of count: Int) -> Int {
        max(0, climbNotes - count + index)
    }

    /// How many notes `climb` has, from G4 up to the leading tone.
    static let climbNotes = 10

    /// Fades out this sound wherever it still plays.
    func stop() {
        GameSoundPlayer.shared.stop(self)
    }
}
