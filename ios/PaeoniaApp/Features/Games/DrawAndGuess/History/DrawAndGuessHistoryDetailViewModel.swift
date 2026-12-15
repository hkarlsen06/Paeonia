import Observation
import PencilKit
import QuartzCore

/// One drawing from "Our drawings": it plays back once at the pace it was drawn,
/// with the word, who drew it, and how the round went.
@Observable
final class DrawAndGuessHistoryDetailViewModel {
    enum DrawingState: Equatable {
        case loading
        case failed
        case ready
    }

    let round: RemoteDrawAndGuessHistoryRound
    private(set) var drawingState: DrawingState = .loading
    private(set) var isFastForwarding = false
    /// The drawing, once it has loaded. The share sheet draws from it.
    private(set) var drawing: PKDrawing?

    @ObservationIgnored private let participants: GameParticipants
    @ObservationIgnored private let drawings: GameHistoryDrawings
    @ObservationIgnored private let monotonicNow: @Sendable () -> TimeInterval
    @ObservationIgnored private var timeline: GameReplayTimeline?
    // Replacing the clock must wake the paused canvas even if the speed stays at 1×.
    private var clock: GameReplayClock?

    init(
        round: RemoteDrawAndGuessHistoryRound,
        participants: GameParticipants,
        drawings: GameHistoryDrawings,
        monotonicNow: @escaping @Sendable () -> TimeInterval = { CACurrentMediaTime() }
    ) {
        self.round = round
        self.participants = participants
        self.drawings = drawings
        self.monotonicNow = monotonicNow
    }

    // MARK: - What the screen shows

    var isDrawer: Bool { round.drawerUserID == participants.currentUserID }

    var word: String {
        DrawAndGuessAnswer.display(round.word)
    }

    /// The partner's name, or "you" in lowercase for use after "by".
    var drawerName: String {
        round.drawerUserID == participants.currentUserID
            ? String(localized: .gamesDrawAndGuessHistoryWhoYou)
            : participants.partnerName
    }

    /// The guesser's name, or "You" for use at the start of a sentence.
    private var guesserName: String {
        round.guesserUserID == participants.currentUserID
            ? String(localized: .gamesDrawAndGuessHistoryGuesserYou)
            : participants.partnerName
    }

    /// "Drawn by Robin · Oct 12".
    var drawnByLine: LocalizedStringResource {
        .gamesDrawAndGuessHistoryDetailDrawnBy(drawerName, round.date.formatted(date: .abbreviated, time: .omitted))
    }

    /// One line about how the round went: "Robin got it in 24 seconds, on the
    /// first try." or "Robin asked for the answer".
    var resultLine: LocalizedStringResource {
        let name = guesserName
        guard round.isSolved else { return .gamesDrawAndGuessResultMissed(name) }
        let tries = round.tries
        switch (round.shownSolveMs, tries) {
        case (let ms?, 1):
            return .gamesDrawAndGuessResultSolvedTimedFirstTry(name, Self.spoken(ms))
        case (let ms?, _):
            return .gamesDrawAndGuessResultSolvedTimedTries(name, Self.spoken(ms), tries)
        case (nil, 1):
            return .gamesDrawAndGuessResultSolvedFirstTry(name)
        case (nil, _):
            return .gamesDrawAndGuessResultSolvedTries(name, tries)
        }
    }

    /// "24 seconds" or "1 minute, 5 seconds".
    static func spoken(_ ms: Int) -> String {
        DrawAndGuessHistoryFormat.duration(ms: ms, width: .wide)
    }

    /// What the share sheet offers, once the drawing has loaded.
    var shareable: PaeoniaShareable? {
        let (me, partner) = participants.players
        return drawing.map { DrawAndGuessShare.shareable(drawing: $0, word: word, drawer: isDrawer ? me : partner) }
    }

    // MARK: - Replay

    /// Loads the drawing and plays it once. With `showsAtOnce` (Reduce Motion) the
    /// finished drawing shows and "Play again" plays it on request.
    func load(showsAtOnce: Bool) async {
        guard drawingState != .ready else { return }
        drawingState = .loading
        let use = GameDrawingUse.drawAndGuess(roundID: round.id, drawerID: round.drawerUserID)
        guard let drawing = await drawings.drawing(for: round.drawingMediaAssetID, use: use) else {
            if !Task.isCancelled {
                drawingState = .failed
            }
            return
        }
        guard !Task.isCancelled else { return }
        timeline = GameReplayTimeline(drawing: drawing)
        self.drawing = drawing
        drawingState = .ready
        startReplay(showsAtOnce: showsAtOnce)
    }

    func retryLoading(showsAtOnce: Bool) async {
        await load(showsAtOnce: showsAtOnce)
    }

    /// "Play again".
    func replay() {
        startReplay(showsAtOnce: false)
    }

    private func startReplay(showsAtOnce: Bool) {
        guard let timeline else { return }
        let wall = monotonicNow()
        var fresh = GameReplayClock(duration: timeline.duration, startingAt: wall)
        if showsAtOnce {
            fresh.finish(at: wall)
        }
        clock = fresh
        isFastForwarding = false
    }

    /// Hold to speed up, release to go back to the drawn pace.
    func setFastForward(_ isOn: Bool) {
        guard var clock, isFastForwarding != isOn else { return }
        let now = monotonicNow()
        guard !isOn || !clock.isFinished(at: now) else { return }
        clock.setRate(isOn ? GameReplayClock.fastForwardRate : 1, at: now)
        self.clock = clock
        isFastForwarding = isOn
    }

    /// "Show the whole drawing" for VoiceOver.
    func showWholeDrawing() {
        guard var clock else { return }
        clock.finish(at: monotonicNow())
        self.clock = clock
        isFastForwarding = false
    }

    /// What `GameReplaySurface` draws on each screen frame.
    var frames: GameReplayFrames {
        GameReplayFrames(
            playback: { [timeline, clock] wall in
                guard let timeline, let clock else { return nil }
                return .init(timeline: timeline, time: clock.replayTime(at: wall))
            },
            isFinished: { [clock] wall in clock?.isFinished(at: wall) ?? false }
        )
    }
}
