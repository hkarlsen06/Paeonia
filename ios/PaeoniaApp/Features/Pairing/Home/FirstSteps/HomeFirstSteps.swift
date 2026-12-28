import Foundation

/// A row on the "Things to try together" card that Home shows after the first day. The
/// order here is the order of the rows.
nonisolated enum HomeFirstStep: String, Codable, CaseIterable, Sendable {
    /// This person's profile photo has a decoration.
    case decoration
    /// Either partner opened a game.
    case game
    /// This person saved a memory.
    case memory
    /// The couple has a countdown.
    case countdown
    /// This person sent a picture from the camera. Saved as "story", the row it replaced, which
    /// someone who posted a story has ticked.
    case camera = "story"
    /// This person answered a question in a topic.
    case topic
}

/// What this phone remembers about one couple's card. A row stays ticked once it was seen
/// done, so deleting the memory or skipping the topic question later does not untick it.
nonisolated struct HomeFirstStepsProgress: Codable, Equatable, Sendable {
    var doneSteps: Set<HomeFirstStep> = []
    /// The person closed the card, or the moment for finishing every row played. It
    /// never shows again for this couple.
    var isClosed = false
}

/// The card's rows as Home shows them.
nonisolated struct HomeFirstSteps: Equatable, Sendable {
    let doneSteps: Set<HomeFirstStep>

    var doneCount: Int { doneSteps.count }
    var totalCount: Int { HomeFirstStep.allCases.count }

    /// Every row is done. The card plays its finish moment, then closes itself.
    var isComplete: Bool { doneCount == totalCount }

    func isDone(_ step: HomeFirstStep) -> Bool {
        doneSteps.contains(step)
    }

    /// The card for a couple, or nil when Home hides it: no saved progress (the first day is
    /// not over), closed, or a row whose state has not loaded yet. A card with every row
    /// done still shows, so its finish moment can play.
    /// `observed` holds a row once the app has loaded what it needs to know, true when done.
    /// Waiting for every row keeps a done row from showing as not done first. The card does not
    /// wait for a row in `failed`, which could not load. It shows that row as not done, and the
    /// row ticks once it loads. With `isRemembered` the card waits for no row.
    static func card(
        progress: HomeFirstStepsProgress?,
        observed: [HomeFirstStep: Bool],
        failed: Set<HomeFirstStep>,
        isRemembered: Bool = false
    ) -> HomeFirstSteps? {
        guard let progress, !progress.isClosed else { return nil }
        var done = progress.doneSteps
        for step in HomeFirstStep.allCases where !done.contains(step) {
            guard let isDone = observed[step] ?? (isRemembered || failed.contains(step) ? false : nil)
            else { return nil }
            if isDone { done.insert(step) }
        }
        return HomeFirstSteps(doneSteps: done)
    }
}
