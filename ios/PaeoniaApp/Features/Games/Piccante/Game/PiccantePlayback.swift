import Foundation

/// Maps server deadlines onto this phone's clock using a request's midpoint.
package nonisolated struct PiccantePlaybackClock: Sendable {
    package let offset: TimeInterval

    package init(serverTime: Date, sentAt: Date, receivedAt: Date) {
        offset = serverTime.timeIntervalSince(sentAt.addingTimeInterval(receivedAt.timeIntervalSince(sentAt) / 2))
    }

    package func localDate(for serverTime: Date) -> Date {
        serverTime.addingTimeInterval(-offset)
    }
}

package nonisolated struct PiccanteBitePlayback: Sendable {
    package let startsAt: Date
    package let playsSound: Bool
}

package nonisolated enum PiccantePlayback {
    package static func plan(bite: PiccanteBite, clock: PiccantePlaybackClock?, reduceMotion: Bool, now: Date)
        -> PiccanteBitePlayback
    {
        let deadline = clock?.localDate(for: bite.playAt)
        let historical = (deadline ?? bite.playAt).timeIntervalSince(now) < -2
        let replaysLocally = deadline == nil || historical
        return PiccanteBitePlayback(
            startsAt: replaysLocally ? now.addingTimeInterval(reduceMotion && historical ? 0 : 0.32) : deadline ?? now,
            playsSound: !reduceMotion || !historical)
    }

    /// The bite's ordinal is shared, so both phones choose the same recording.
    package static func variation(gameNumber: Int, biteIndex: Int) -> Int {
        (gameNumber % 5 + biteIndex % 5) % 5
    }

    package static func delay(until deadline: Date, now: Date) -> TimeInterval {
        max(0, deadline.timeIntervalSince(now))
    }
}
