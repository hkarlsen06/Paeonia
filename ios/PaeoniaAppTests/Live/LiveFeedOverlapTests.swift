import Foundation
import Testing
@testable import PaeoniaApp

struct LiveFeedOverlapTests {
    private typealias Walk = LiveFeedOverlap.Walk<LiveFeedPosition>

    private static let pager = LiveFeedOverlap.Pager<LiveFeedPosition>(
        position: { $0 },
        rereadingWindow: { cursor in
            LiveFeedPosition(
                updatedAt: Date(timeIntervalSince1970: Double(cursor.milliseconds) / 1_000 - LiveFeedOverlap.window),
                id: LiveFeedOverlap.lowestID
            )
        }
    )

    private static let start = ContinuousClock.now

    private static func row(_ seconds: TimeInterval, _ number: Int) -> LiveFeedPosition {
        LiveFeedPosition(updatedAt: Date(timeIntervalSince1970: seconds), id: String(format: "row-%04d", number))
    }

    private static func window(_ cursor: LiveFeedPosition) -> LiveFeedPosition {
        pager.rereadingWindow(cursor)
    }

    private static func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .milliseconds(Int64((seconds * 1_000).rounded()))
    }

    /// Hands the walk results ending at `lasts`, nil for an empty one, and returns what it did.
    private static func results(
        _ lasts: [LiveFeedPosition?],
        to walk: inout Walk,
        at seconds: Double = 0
    ) -> [Walk.Action] {
        lasts.map { walk.page(last: $0, now: at(seconds)) }
    }

    /// 201 rows changed within ten seconds. A page of 200 that ends at the cursor is not the end.
    @Test func twoHundredAndOneRowsInsideTheWindowAreAllRead() {
        let row200 = Self.row(1_009, 200)
        let row201 = Self.row(1_009, 201)
        var walk = Walk(pager: Self.pager, from: nil)
        #expect(walk.reading == nil)
        let first = Self.results([row200, row201, nil], to: &walk)
        #expect(first == [.read(from: row200), .read(from: row201), .listen])
        #expect(walk.cursor == row201)

        // The phone stored row 200 and was closed. The window read returns the same 200 rows.
        var relaunched = Walk(pager: Self.pager, from: row200)
        let again = Self.results([row200, row201, nil], to: &relaunched)
        #expect(again == [.read(from: row200), .read(from: row201), .listen])
        #expect(relaunched.cursor == row201)
    }

    @Test func aWindowFullerThanTwoPagesIsWalkedToTheEnd() {
        let cursor = Self.row(1_000, 999)
        var walk = Walk(pager: Self.pager, from: cursor)
        let actions = Self.results([Self.row(992, 1), Self.row(996, 2), cursor, nil], to: &walk)
        #expect(actions == [.read(from: Self.row(992, 1)), .read(from: Self.row(996, 2)), .read(from: cursor), .listen])
        #expect(walk.cursor == cursor)
        #expect(walk.unsettled?.from == Self.window(cursor))
        #expect(walk.unsettled?.readAgainAt == Self.at(10))
    }

    /// The walk left the window behind. Once a late write there has committed, the feed reads the
    /// window again, and then has nothing left to read again.
    @Test func aWriteThatCommitsLateInsideTheWindowIsReadAfterTheWalk() {
        let cursor = Self.row(1_000, 999)
        var walk = Walk(pager: Self.pager, from: cursor)
        _ = Self.results([cursor, nil], to: &walk)

        let early = walk.wake(now: Self.at(5))
        #expect(early == .listen)
        let due = walk.wake(now: Self.at(10))
        #expect(due == .read(from: Self.window(cursor)))
        let reread = Self.results([cursor, nil], to: &walk, at: 10)
        #expect(reread == [.read(from: cursor), .listen])
        #expect(walk.unsettled == nil)
        let later = walk.wake(now: Self.at(60))
        #expect(later == .listen)
    }

    /// A deleted row comes again with the window. It does not end the walk or move the cursor back.
    @Test func aDeletedRowSeenTwiceKeepsTheWalkGoingAndTheCursorInPlace() {
        let deleted = Self.row(1_000, 7)
        var walk = Walk(pager: Self.pager, from: deleted)
        let first = Self.results([Self.row(995, 3)], to: &walk)
        #expect(first == [.read(from: Self.row(995, 3))])
        #expect(walk.cursor == deleted)
        #expect(!walk.moves(to: Self.row(995, 3)))
        let rest = Self.results([deleted, nil], to: &walk)
        #expect(rest == [.read(from: deleted), .listen])
        #expect(walk.cursor == deleted)
    }

    @Test func anEmptyFeedListensFromTheStart() {
        var walk = Walk(pager: Self.pager, from: nil)
        let actions = Self.results([nil], to: &walk)
        #expect(actions == [.listen])
        #expect(walk.cursor == nil)
        #expect(walk.unsettled == nil)
        let later = walk.wake(now: Self.at(60))
        #expect(later == .listen)
    }

    /// A stretch still owed its second read is not stored, so a start reads two windows back.
    @Test func aRelaunchReadsFromTwoWindowsBeforeTheStoredCursor() {
        let stored = Self.row(1_000, 5)
        let walk = Walk(pager: Self.pager, from: stored)
        #expect(walk.reading == Self.window(Self.window(stored)))
        #expect(walk.cursor == stored)
        #expect(!walk.moves(to: stored))
        #expect(walk.moves(to: Self.row(1_000, 6)))
    }

    /// A first launch walks the whole history but reads again only its last ten seconds.
    @Test func aLongHistoryIsReadAgainOnlyForItsLastWindow() {
        var walk = Walk(pager: Self.pager, from: nil)
        _ = Self.results([Self.row(100, 1), Self.row(5_000, 2), nil], to: &walk)
        #expect(walk.unsettled?.from == Self.window(Self.row(5_000, 2)))
    }

    /// The partner's change arrives on the subscription the feed listens on. The rows older than
    /// the window before it have committed, so only the window is read again.
    @Test func aChangeWhileListeningIsWalkedAndItsWindowReadAgain() {
        var walk = Walk(pager: Self.pager, from: nil)
        _ = Self.results([Self.row(100, 1), nil], to: &walk)
        _ = walk.wake(now: Self.at(10))
        let settled = Self.results([Self.row(100, 1), nil], to: &walk, at: 10)
        #expect(settled == [.read(from: Self.row(100, 1)), .listen])
        #expect(walk.unsettled == nil)

        let change = Self.results([Self.row(200, 2), nil], to: &walk, at: 20)
        #expect(change == [.read(from: Self.row(200, 2)), .listen])
        #expect(walk.unsettled?.from == Self.window(Self.row(200, 2)))
        #expect(walk.cursor == Self.row(200, 2))
    }

    /// The partner's slow write W started at 1,000 and commits at 3 seconds. Q at 1,001 is read
    /// at 1 second, so W is owed a read at 11. Another change E at 10.5 seconds keeps that read at
    /// 11 and from before W, and the read at 11 leaves E's own stretch for later.
    @Test func aLateWriteIsReadAgainThoughAnotherChangeArrivesBeforeItsTime() {
        let earlier = Self.row(980, 1)
        let quick = Self.row(1_001, 3)
        let other = Self.row(1_010.5, 4)
        var walk = Walk(pager: Self.pager, from: nil)
        _ = Self.results([earlier, nil], to: &walk, at: -20)
        _ = walk.wake(now: Self.at(-10))
        _ = Self.results([earlier, nil], to: &walk, at: -10)
        #expect(walk.unsettled == nil)

        _ = Self.results([quick, nil], to: &walk, at: 1)
        #expect(walk.unsettled?.from == Self.window(quick))
        #expect(walk.unsettled?.readAgainAt == Self.at(11))
        _ = Self.results([other, nil], to: &walk, at: 10.5)
        #expect(walk.unsettled?.from == Self.window(quick))
        #expect(walk.unsettled?.readAgainAt == Self.at(11))

        #expect(walk.wake(now: Self.at(11)) == .read(from: Self.window(quick)))
        let reread = Self.results([other, nil], to: &walk, at: 11)
        #expect(reread == [.read(from: other), .listen])
        #expect(walk.unsettled?.from == Self.window(other))
        #expect(walk.unsettled?.readAgainAt == Self.at(20.5))
        #expect(walk.wake(now: Self.at(20.5)) == .read(from: Self.window(other)))
        _ = Self.results([other, nil], to: &walk, at: 20.5)
        #expect(walk.unsettled == nil)
    }

    @Test func aLateWriteIsReadWhileChangesKeepArrivingEveryFewSeconds() {
        let late = Rows.Row(id: 2, startsAt: 0, commitsAt: 3)
        let stream = (0..<11).map { Rows.Row(id: 10 + $0, startsAt: 1 + 3 * Double($0)) }
        var feed = Rows(rows: [Rows.Row(id: 1, startsAt: -20), late] + stream)
        feed.start(from: nil, at: -20)
        feed.advance(to: 60)
        #expect(feed.readAfterCommitting.contains(late.id))
        #expect(feed.walk.unsettled == nil)
    }

    /// The phone closes after E moved the stored cursor past W's window and before W's read at 11.
    /// The start reads two windows back from the stored cursor, so W is read.
    @Test func aRelaunchReadsALateWriteTheClosedFeedStillOwed() {
        let late = Rows.Row(id: 2, startsAt: 0, commitsAt: 3)
        var feed = Rows(rows: [
            Rows.Row(id: 1, startsAt: -20),
            late,
            Rows.Row(id: 3, startsAt: 1),
            Rows.Row(id: 4, startsAt: 10.5)
        ])
        feed.start(from: nil, at: -20)
        feed.advance(to: 10.7)
        #expect(!feed.readAfterCommitting.contains(late.id))
        #expect(feed.walk.cursor == Self.row(1_010.5, 4))

        feed.start(from: feed.walk.cursor, at: 10.7)
        #expect(feed.readAfterCommitting.contains(late.id))
    }

    /// A feed whose rows commit at given times, and a phone that walks it a tenth of a second at a
    /// time. A row's position is when its write started, 1,000 seconds after the epoch at time 0.
    private struct Rows {
        struct Row {
            let id: Int
            let startsAt: Double
            let commitsAt: Double

            init(id: Int, startsAt: Double, commitsAt: Double? = nil) {
                self.id = id
                self.startsAt = startsAt
                self.commitsAt = commitsAt ?? startsAt
            }

            var position: LiveFeedPosition {
                LiveFeedOverlapTests.row(1_000 + startsAt, id)
            }
        }

        let rows: [Row]
        var walk = Walk(pager: LiveFeedOverlapTests.pager, from: nil)
        var now: Double = 0
        /// The rows the phone read at or after they committed.
        var readAfterCommitting: Set<Int> = []

        /// Opens the feed from a stored cursor, as a launch does.
        mutating func start(from stored: LiveFeedPosition?, at time: Double) {
            now = time
            walk = Walk(pager: LiveFeedOverlapTests.pager, from: stored)
            follow(.read(from: walk.reading))
        }

        /// Delivers each commit after where the phone listens, and each wake-up, until `time`.
        mutating func advance(to time: Double) {
            while now < time - 0.05 {
                now = ((now + 0.1) * 10).rounded() / 10
                let committing = rows.contains {
                    abs($0.commitsAt - now) < 0.05 && Self.isAfter($0.position, walk.reading)
                }
                if walk.isListening, committing { follow(.read(from: walk.reading)) }
                follow(walk.wake(now: LiveFeedOverlapTests.at(now)))
            }
        }

        private mutating func follow(_ first: Walk.Action) {
            var action = first
            while case let .read(from) = action {
                let committed = rows.filter { $0.commitsAt <= now + 0.05 && Self.isAfter($0.position, from) }
                readAfterCommitting.formUnion(committed.map(\.id))
                action = walk.page(last: committed.map(\.position).max(), now: LiveFeedOverlapTests.at(now))
            }
        }

        private static func isAfter(_ position: LiveFeedPosition, _ cursor: LiveFeedPosition?) -> Bool {
            cursor.map { $0 < position } ?? true
        }
    }
}
