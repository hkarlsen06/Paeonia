import Foundation

/// How this phone has shown one of the app's swipes (`Swipe`), and whether the person has
/// used it. First what the swipe opens peeks in, on different days, as often as the swipe's
/// `peekLimit` says. Someone who still opens it with its button after that gets one tip in
/// words. Under Reduce Motion nothing peeks, so the button opens count from the first.
/// Everything stops once they swipe. It is per phone, like the how-to-play cards.
///
/// A swipe with a lesson (`lessonIsDue`) teaches it on the first tap of its button, which
/// replaces the word tip and any peek after it.
nonisolated struct SwipeLessons: Codable, Equatable {
    /// Opens with the button that count before the tip shows.
    static let buttonOpensBeforeTip = 2

    /// The swipe's own limit, which the subscript sets on every read. It is not saved.
    private(set) var peekLimit = 0
    private(set) var peekCount = 0
    private(set) var lastPeek: Date?
    private(set) var hasSwiped = false
    private(set) var buttonOpensAfterPeeks = 0
    /// The tip shows when what the button opened next closes, on a screen the swipe works on.
    private(set) var tipIsDue = false
    private(set) var tipShown = false
    private(set) var lessonShown = false

    private enum CodingKeys: String, CodingKey {
        case peekCount, lastPeek, hasSwiped, buttonOpensAfterPeeks, tipIsDue, tipShown, lessonShown
    }

    var lessonIsDue: Bool { !hasSwiped && !lessonShown }

    /// A screen shown at `date` shows the peek. At most one a day, so the peeks are spread
    /// over the first days of use.
    func peekIsDue(at date: Date, calendar: Calendar) -> Bool {
        guard !hasSwiped, !lessonShown, peekCount < peekLimit else { return false }
        return lastPeek.map { !calendar.isDate($0, inSameDayAs: date) } ?? true
    }

    mutating func peeked(at date: Date) {
        peekCount += 1
        lastPeek = date
    }

    /// No peek on the day of `date`, as if one had shown, without using one up. The day
    /// onboarding ends has its own moments on screen.
    mutating func holdPeeks(on date: Date) {
        lastPeek = date
    }

    mutating func taught() {
        lessonShown = true
    }

    mutating func swiped() {
        hasSwiped = true
        tipIsDue = false
    }

    /// `peeksCanShow` is false where no peek runs, under Reduce Motion.
    mutating func openedWithButton(peeksCanShow: Bool) {
        guard !hasSwiped, !tipShown, !lessonShown, !peeksCanShow || peekCount >= peekLimit else { return }
        buttonOpensAfterPeeks += 1
        tipIsDue = buttonOpensAfterPeeks >= Self.buttonOpensBeforeTip
    }

    /// True once, when the tip should show now.
    mutating func takeTip() -> Bool {
        guard tipIsDue else { return false }
        tipIsDue = false
        tipShown = true
        return true
    }
}

extension SwipeLessons {
    /// The swipes the app teaches, each with its own lessons, saved under its key.
    enum Swipe: String {
        /// Up on a game screen, for the game's chat.
        case gameChat = "paeonia.games.chatSwipeLessons.v1"
        /// In from the right edge of the screen, for Just us.
        case justUs = "paeonia.chats.justUsSwipeLessons.v1"

        /// How many times the swipe's peek shows. Just us has a lesson on its button's first
        /// tap, so one peek is enough to start.
        var peekLimit: Int {
            switch self {
            case .gameChat: 3
            case .justUs: 1
            }
        }
    }

    /// This phone's lessons for `swipe`. A change is saved at once.
    static subscript(swipe: Swipe) -> SwipeLessons {
        get {
            var lessons = UserDefaults.standard.data(forKey: swipe.rawValue)
                .flatMap { try? JSONDecoder().decode(SwipeLessons.self, from: $0) } ?? SwipeLessons()
            lessons.peekLimit = swipe.peekLimit
            return lessons
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: swipe.rawValue) }
    }
}
