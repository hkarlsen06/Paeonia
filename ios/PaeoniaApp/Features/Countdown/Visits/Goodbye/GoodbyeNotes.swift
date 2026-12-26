import Foundation

/// A hidden letter this person sent, and the goodbye it was set for.
nonisolated struct GoodbyeLetter: Codable, Equatable, Sendable {
    let letterID: UUID
    let goodbye: LetterGoodbye
}

/// What this phone remembers about hidden letters. The server and the partner know none of it. It
/// goes with the visits when the person leaves the couple.
nonisolated struct GoodbyeNotes: Codable, Equatable, Sendable {
    /// The visits whose offer on Us this person closed, or hid a letter for.
    var closedVisitIDs: Set<UUID> = []
    /// The last letter, which Us follows until it arrives.
    var letter: GoodbyeLetter?
    /// The time zone the partner last had while the two were apart, only to suggest when a letter
    /// arrives. One value without a date, never shown as a place.
    var partnerZoneID: String?

    /// This person hid `sent`, so Us stops offering for that visit.
    mutating func follow(_ sent: GoodbyeLetter) {
        letter = sent
        closedVisitIDs = sent.goodbye.visitIDs
    }

    /// The author took back the letter, so Us may offer to hide one again.
    mutating func forgetLetter(_ letterID: UUID) {
        guard letter?.letterID == letterID else { return }
        letter = nil
        closedVisitIDs = []
    }

    /// Remembers `zoneID`, the partner's zone as the status feed has it, while they are apart. It
    /// goes when they turn location sharing off. A pause hides the zone too, and must not show, so
    /// a missing zone alone changes nothing.
    mutating func followPartnerZone(_ zoneID: String?, sharesLocation: Bool?, isApart: Bool) {
        guard let sharesLocation else { return }
        if !sharesLocation {
            partnerZoneID = nil
        } else if isApart, let zoneID {
            partnerZoneID = zoneID
        }
    }
}

nonisolated extension LetterGoodbye {
    /// The goodbye after `stay`. Nil when it ends later than a letter may wait.
    init?(after stay: VisitStay, today: LockScreenCalendarDate) {
        guard today.days(until: stay.lastDay) <= Self.furthestDays else { return nil }
        self.init(day: stay.lastDay, visitIDs: stay.visitIDs)
    }
}

nonisolated extension CoupleVisits {
    /// The goodbye a letter that waits for `goodbye` should wait for instead, once either partner has
    /// moved a visit or they are together again: the end of the visit that holds `today`, or else of
    /// the ones `goodbye` names. Nil while `goodbye` still holds.
    func renewed(_ goodbye: LetterGoodbye, today: LockScreenCalendarDate) -> LetterGoodbye? {
        let last = lastDay(of: goodbye)
        guard let stay = stay(on: today) ?? last.flatMap(stay(on:)),
              let current = LetterGoodbye(after: stay, today: today), current != goodbye
        else { return nil }
        return current
    }

    /// The partners have parted after `goodbye`, as the visits and the two phones tell it now. Until
    /// then they may sit beside each other, so Us says nothing about a hidden letter.
    func isOver(_ goodbye: LetterGoodbye, isNearby: Bool, today: LockScreenCalendarDate) -> Bool {
        !isNearby && stay(on: today) == nil && lastDay(of: goodbye) ?? goodbye.day < today
    }

    /// The last day of the visits `goodbye` names, as they are now. Nil when they are gone. One that now
    /// starts later than the day after the goodbye is another meeting, so it doesn't count. The server has
    /// the same rule (`visitsTogether` in `backend/convex/lib/visits.ts`).
    func lastDay(of goodbye: LetterGoodbye) -> LockScreenCalendarDate? {
        visits.filter { visit in
            guard let start = LockScreenCalendarDate(visit.startDate) else { return false }
            return goodbye.visitIDs.contains(visit.id) && goodbye.day.days(until: start) <= 1
        }.compactMap { LockScreenCalendarDate($0.endDate) }.max()
    }
}

/// What Us says about a hidden letter. Both partners get the same offer, so it never hints that the
/// other has written. The two sit beside each other during the visit, so nothing shows from when the
/// letter is hidden until the visit is over.
nonisolated enum HomeGoodbyeLine: Equatable, Sendable {
    /// Offers to hide one, from the first day of the visit.
    case offer(LetterGoodbye)
    /// This person's letter still waits, after the visit.
    case waits(Letter, arrives: Date)

    /// When the line goes away on its own. Any other change comes with a new day or new visits.
    func ends(calendar: Calendar = .current) -> Date {
        switch self {
        case let .offer(goodbye): goodbye.offerEnds(calendar: calendar)
        case let .waits(_, arrives): arrives
        }
    }

    init?(
        visits: CoupleVisits, isNearby: Bool, notes: GoodbyeNotes, letter: (UUID) -> Letter?,
        now: Date, calendar: Calendar = .current
    ) {
        let today = LockScreenCalendarDate(containing: now, in: calendar)
        if let stay = visits.stay(on: today) {
            guard notes.closedVisitIDs.isDisjoint(with: stay.visitIDs),
                  let goodbye = LetterGoodbye(after: stay, today: today), now < goodbye.offerEnds(calendar: calendar)
            else { return nil }
            self = .offer(goodbye)
            return
        }
        guard let sent = notes.letter, visits.isOver(sent.goodbye, isNearby: isNearby, today: today),
              let letter = letter(sent.letterID), letter.state == .sealed,
              let arrives = letter.deliverAt, arrives > now
        else { return nil }
        self = .waits(letter, arrives: arrives)
    }
}
