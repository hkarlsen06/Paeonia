import Foundation

/// Where a letter is (`backend/convex/lib/letters.ts`). The recipient's phone never gets a
/// sealed letter, and gets a delivered one without its note and photo until it is opened.
nonisolated enum LetterState: String, Codable, Sendable {
    case sealed
    case delivered
    case opened
}

/// When a letter arrives. Only the author's phone knows it. A `together` letter has no time and
/// arrives when the partners next meet. An `openWhen` letter waits until its recipient opens it.
nonisolated enum LetterDeliveryKind: String, Codable, Sendable {
    case now
    case at
    case morning
    case together
    case openWhen = "open_when"
}

/// One letter as the server shows it to this person (`letters:get_letters`).
nonisolated struct Letter: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let authorUserID: UUID
    let recipientUserID: UUID
    /// Nil before opening and when this device lacks the letter key.
    let templateKey: LetterTemplate.Key?
    /// Nil before opening and when this device lacks the letter key.
    let body: String?
    let mediaAssetID: UUID?
    let deliveryKind: LetterDeliveryKind?
    let deliverAt: Date?
    var state: LetterState
    let deliveredAt: Date?
    var openedAt: Date?
    /// When it was written. Nil on a letter this person received and has not opened.
    let createdAt: Date?
    var unreadable: Bool?
    /// What stands on the envelope of an "Open when" letter. Its recipient reads it before opening.
    /// Nil on other letters, and when this phone can't read it.
    var occasion: LetterOccasion?
    /// The time its author asked for, once a longer visit moved a hidden letter to `deliverAt`.
    var askedDeliverAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case authorUserID = "author_user_id"
        case recipientUserID = "recipient_user_id"
        case templateKey = "template_key"
        case body
        case mediaAssetID = "media_asset_id"
        case deliveryKind = "delivery_kind"
        case deliverAt = "deliver_at"
        case state
        case deliveredAt = "delivered_at"
        case openedAt = "opened_at"
        case createdAt = "created_at"
        case unreadable
        case occasion
        case askedDeliverAt = "asked_deliver_at"
    }
}

nonisolated extension Letter {
    /// An "Open when" letter its recipient has not opened yet.
    var isForLater: Bool { deliveryKind == .openWhen && state == .sealed }

    /// Whether the letter arrives when its author asked. The server sends a letter whose time passed
    /// on the way at once, with the time it got there, and moves a hidden one to after its visit. It
    /// keeps milliseconds, so the times may differ by less than a second.
    func arrives(as asked: LetterDelivery) -> Bool {
        guard deliveryKind == asked.kind else { return false }
        guard case let .at(date) = asked else { return true }
        guard let deliverAt else { return false }
        return abs((askedDeliverAt ?? deliverAt).timeIntervalSince(date)) < 1
            || abs(deliverAt.timeIntervalSince(date)) < 1 || (state != .sealed && deliverAt > date)
    }

    /// What to show for the envelope of an "Open when" letter. Nil on other letters.
    var envelopeLine: String? {
        guard deliveryKind == .openWhen else { return nil }
        return occasion?.text ?? String(localized: .mailOccasionUnreadable)
    }

    /// What the author reads about a letter they sent. The server sends no time for a morning
    /// letter while the partner keeps their location to themselves, because 08:00 on the
    /// partner's clock would give their time zone away.
    func sentStatus(partnerName: String) -> String {
        switch state {
        case .sealed:
            if isForLater { return String(localized: .mailStatusNotOpened(partnerName)) }
            if let deliverAt {
                let when = deliverAt.formatted(.dateTime.weekday(.wide).day().month().hour().minute())
                return String(localized: .mailStatusArrives(when))
            }
            return deliveryKind == .morning
                ? String(localized: .mailStatusArrivesMorning(partnerName))
                : String(localized: .mailStatusWaitsForMeeting)
        case .delivered:
            return String(localized: .mailStatusDelivered)
        case .opened:
            return String(localized: .mailStatusOpened(partnerName))
        }
    }
}

/// The two lists of the mailbox. The server names them `received` and `sent`.
nonisolated enum MailboxTab: String, Codable, Hashable, Sendable {
    case received
    case sent
}

/// Where a mailbox list goes on, which is the last letter of a page as the server gave it.
nonisolated struct LetterCursor: Codable, Equatable, Sendable {
    let at: String
    let id: UUID
}

/// Letters of one mailbox list, newest first, and where the older ones start.
nonisolated struct MailPage: Codable, Equatable, Sendable {
    var letters: [Letter] = []
    /// Nil when no older letters exist.
    var nextBefore: LetterCursor?

    enum CodingKeys: String, CodingKey {
        case letters
        case nextBefore = "next_before"
    }
}

/// This person's Mail as the server last sent it, with the letters waiting to be opened
/// (oldest first) and the newest page of each list. It is the result of `letters:get_letters`
/// and what this phone stores. Older pages stay in memory while the mailbox is open.
nonisolated struct MailSnapshot: Codable, Equatable, Sendable {
    var waiting: [Letter] = []
    var received = MailPage()
    var sent = MailPage()
    /// "Open when" letters this person received and has not opened, with only their envelopes.
    /// Nil from a server or a stored file from before them.
    var forLater: [Letter]?

    enum CodingKeys: String, CodingKey {
        case waiting, received, sent
        case forLater = "for_later"
    }

    subscript(tab: MailboxTab) -> MailPage {
        tab == .received ? received : sent
    }

    /// Every letter the snapshot holds, each once.
    var letters: [Letter] {
        var seen = Set<UUID>()
        return (waiting + (forLater ?? []) + received.letters + sent.letters).filter { seen.insert($0.id).inserted }
    }
}

/// Which letters show where, so the views, the badge and the tests share one rule.
nonisolated enum MailTimeline {
    /// The order of a list. Received letters go by when they arrived, sent ones by when they
    /// were written, then by id, as the server pages them.
    static func precedes(_ lhs: Letter, _ rhs: Letter, in tab: MailboxTab) -> Bool {
        let left = sortDate(lhs, in: tab), right = sortDate(rhs, in: tab)
        if left != right { return left > right }
        return lhs.id.uuidString.lowercased() > rhs.id.uuidString.lowercased()
    }

    private static func sortDate(_ letter: Letter, in tab: MailboxTab) -> Date {
        (tab == .received ? letter.deliveredAt : letter.createdAt) ?? .distantPast
    }

    /// The server's newest page followed by the older letters this phone already had after
    /// it, so loading older letters goes on where `known` ended. A page that shares no letter
    /// with `known` means more than a page arrived since, and keeping the older letters would
    /// leave a hole, so the list starts again from the page.
    static func merged(_ page: MailPage, keeping known: MailPage, in tab: MailboxTab) -> MailPage {
        guard page.nextBefore != nil, let end = page.letters.last else { return page }
        let pageIDs = Set(page.letters.map(\.id))
        guard known.letters.contains(where: { pageIDs.contains($0.id) }) else { return page }
        let older = known.letters.filter { !pageIDs.contains($0.id) && precedes(end, $0, in: tab) }
        guard !older.isEmpty else { return page }
        return MailPage(letters: page.letters + older, nextBefore: known.nextBefore)
    }

    /// Letters that arrived for this person and wait to be opened, oldest first.
    static func waiting(_ letters: [Letter], for userID: UUID?) -> [Letter] {
        letters
            .filter { $0.recipientUserID == userID && $0.state == .delivered }
            .sorted { ($0.deliveredAt ?? .distantPast) < ($1.deliveredAt ?? .distantPast) }
    }
}

/// When a letter is set to arrive, as the composer offers it.
nonisolated enum LetterDelivery: Codable, Equatable, Sendable {
    case now
    case morning
    case at(Date)
    case together
    case openWhen(LetterOccasion)

    var kind: LetterDeliveryKind {
        switch self {
        case .now: .now
        case .morning: .morning
        case .at: .at
        case .together: .together
        case .openWhen: .openWhen
        }
    }

    var occasion: LetterOccasion? {
        if case let .openWhen(occasion) = self { occasion } else { nil }
    }

    /// The next 08:00 in `timeZone` after `now`, which is when the server delivers a morning letter.
    static func nextMorning(after now: Date, in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: now) ?? now
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today
    }

    /// When a birthday card arrives unless its author picks a time: 08:00 in `timeZone` on the
    /// next `birthday` (`yyyy-MM-dd`), the day itself included, and now once 08:00 on the day
    /// has passed. A 29 February birthday falls on 28 February in other years, as everywhere in
    /// the app. Nil for a date it cannot read.
    static func birthdayMorning(_ birthday: String, in timeZone: TimeZone, after now: Date) -> LetterDelivery? {
        guard let date = LockScreenCalendarDate(birthday) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = LockScreenCalendarDate(containing: now, in: calendar)
        let next = date.nextOccurrence(repeating: .yearly, onOrAfter: today).date
        guard let day = next.startOfDay(in: calendar),
              let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day)
        else { return nil }
        return morning > now ? .at(morning) : .now
    }
}

/// What the composer's delivery step offers, as `letters:get_letter_delivery_options` read it
/// when the composer opened.
nonisolated struct MailDeliveryOptions: Decodable, Equatable, Sendable {
    /// The zone the partner's morning letters follow. Nil without a partner.
    var partnerTimeZoneID: String?
    var togetherNow = false
    /// The first day of the next visit (`yyyy-MM-dd`) that starts after today, when a letter
    /// written now would arrive on its evening.
    var nextVisitStartDate: String?
    /// The next visit starts too soon for a letter written now to arrive on its evening.
    var nextVisitTooSoon = false
    var bothShareLocation = false
    /// The partner's birthday (`yyyy-MM-dd`) as saved in Settings. Nil when nobody saved it.
    var partnerBirthday: String?
    /// False while no app the partner uses knows "Open when" letters. Nil from an older server.
    var takesOpenWhen: Bool?

    enum CodingKeys: String, CodingKey {
        case partnerTimeZoneID = "partner_time_zone_id"
        case partnerBirthday = "partner_birthday"
        case togetherNow = "together_now"
        case nextVisitStartDate = "next_visit_start_date"
        case nextVisitTooSoon = "next_visit_too_soon"
        case bothShareLocation = "both_share_location"
        case takesOpenWhen = "takes_open_when"
    }

    /// How a letter for the next meeting would arrive, or why it can't be sent now.
    enum NextMeeting: Equatable, Sendable {
        /// At the visit that starts on `start`, or sooner when the phone shows the partners
        /// together and `byLocation` holds.
        case visit(start: Date, byLocation: Bool)
        /// When the phone shows the partners together.
        case location
        /// The partners are together today, so the next meeting is not this one.
        case togetherNow
        /// The next visit starts too soon to wait for, and location can't tell.
        case visitTooSoon
        /// No visit is planned and location can't tell.
        case unplanned

        var offersLetter: Bool {
            switch self {
            case .visit, .location: true
            case .togetherNow, .visitTooSoon, .unplanned: false
            }
        }
    }

    /// False while a draft can't be sent with the arrival it chose, as for a next meeting that
    /// can't be told. `MailViewModel.partnerNeedsUpdate` answers for an "Open when" letter.
    func allows(_ delivery: LetterDelivery) -> Bool {
        switch delivery {
        case .now, .morning, .at, .openWhen: true
        case .together: nextMeeting().offersLetter
        }
    }

    func nextMeeting(calendar: Calendar = .current) -> NextMeeting {
        if togetherNow { return .togetherNow }
        if let start = nextVisitStartDate.flatMap(LockScreenCalendarDate.init)?.startOfDay(in: calendar) {
            return .visit(start: start, byLocation: bothShareLocation)
        }
        if bothShareLocation { return .location }
        return nextVisitTooSoon ? .visitTooSoon : .unplanned
    }
}
