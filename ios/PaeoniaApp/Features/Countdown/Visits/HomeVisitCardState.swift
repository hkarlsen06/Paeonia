import Foundation

/// What the Us tab's visit card shows on one day (`HomeVisitCard`).
nonisolated enum HomeVisitCardState: Equatable, Sendable {
    /// Nothing: the cache isn't read yet.
    case hidden
    /// "When do you meet next?"
    case prompt
    /// The same question after the person moved it under the other cards. It comes back to the
    /// top on `promptReturnDay`.
    case movedPrompt
    /// The next visit, which has not started yet.
    case visit(Visit)
    /// The same visit after the person moved it under the other cards. It stays there until
    /// the visit starts.
    case movedVisit(Visit)
    /// A visit holds today. `until` is the last day of the visits in a row that hold today,
    /// overlapping or back to back, and `place` is the place of the latest one that has started.
    case together(until: LockScreenCalendarDate, place: MemoryPlace?)
    /// Both people are sharing nearby positions and have no current or upcoming visit.
    case togetherToday

    init(
        visits: CoupleVisits,
        on today: LockScreenCalendarDate,
        nearby: Bool = false,
        promptReturnDay: LockScreenCalendarDate?,
        movedVisitID: UUID?
    ) {
        if let stay = visits.stay(on: today) {
            self = .together(until: stay.lastDay, place: stay.place)
        } else if let next = visits.currentOrNext(on: today) {
            self = next.id == movedVisitID ? .movedVisit(next) : .visit(next)
        } else if nearby {
            self = .togetherToday
        } else {
            self = promptReturnDay.map { today < $0 } == true ? .movedPrompt : .prompt
        }
    }

    /// Whether the card sits under the other cards.
    var isMovedDown: Bool {
        switch self {
        case .movedPrompt, .movedVisit: true
        case .hidden, .prompt, .visit, .together, .togetherToday: false
        }
    }
}

/// The visits in a row that hold one day, overlapping or back to back.
nonisolated struct VisitStay: Equatable, Sendable {
    let visitIDs: Set<UUID>
    let lastDay: LockScreenCalendarDate
    /// The place of the latest visit that holds the day.
    let place: MemoryPlace?
}

nonisolated extension CoupleVisits {
    /// Nil when no visit holds `day`.
    func stay(on day: LockScreenCalendarDate) -> VisitStay? {
        let dated = visits.compactMap(DatedVisit.init)
        var inRow = dated.filter { $0.start <= day && day <= $0.end }
        guard let latest = inRow.max(by: { $0.start < $1.start }), var lastDay = inRow.map(\.end).max() else {
            return nil
        }
        while true {
            let next = dated.filter { $0.start.days(until: lastDay) >= -1 && $0.end > lastDay }
            guard let later = next.map(\.end).max() else { break }
            inRow += next
            lastDay = later
        }
        return VisitStay(visitIDs: Set(inRow.map(\.visit.id)), lastDay: lastDay, place: latest.visit.place)
    }
}

nonisolated private struct DatedVisit {
    let visit: Visit
    let start: LockScreenCalendarDate
    let end: LockScreenCalendarDate

    init?(_ visit: Visit) {
        guard let start = LockScreenCalendarDate(visit.startDate),
              let end = LockScreenCalendarDate(visit.endDate)
        else { return nil }
        self.visit = visit
        self.start = start
        self.end = end
    }
}
