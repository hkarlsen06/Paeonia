import Foundation

nonisolated extension LockScreenCache {
    /// The extension has no account keys. Keep only validated routing and progress
    /// fields, including when an older server or cache still carries names or dates.
    var forExtension: Self {
        let current = snapshot
        let game = current.games.firstMyTurnKind.flatMap(GameLiveActivityAttributes.Game.init(rawValue:))
        let day = current.coupleDay.flatMap { day in
            day.localDate.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) == nil ? nil : day
        }
        return Self(
            fetchedAt: fetchedAt,
            snapshot: LockScreenSnapshot(
                generatedAt: current.generatedAt, coupleID: current.coupleID, partner: nil, startedOn: nil,
                dates: .init(countdowns: [], birthdays: []), distance: nil, coupleDay: day,
                streak: current.streak, dailyQuestion: current.dailyQuestion,
                games: .init(myTurnCount: current.games.myTurnCount, firstMyTurnKind: game?.rawValue),
                battery: nil, weather: nil
            )
        )
    }
}
