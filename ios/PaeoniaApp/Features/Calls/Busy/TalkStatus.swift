import Foundation

/// Free to talk or busy, as the server keeps it (`set_talk_status` in `backend/convex/memberStatus.ts`).
nonisolated struct TalkStatus: Decodable, Equatable, Sendable {
    let busy: Bool
    /// Nil while busy until turned off.
    let busyUntil: Date?

    static let free = TalkStatus(busy: false, busyUntil: nil)

    enum CodingKeys: String, CodingKey {
        case busy
        case busyUntil = "busy_until"
    }

    /// The server ends a busy time at its end, and this hides one the phone has not heard end yet.
    func isBusy(at now: Date) -> Bool {
        busy && (busyUntil.map { $0 > now } ?? true)
    }
}

/// How long the person shows as busy when they set it by hand. Every choice ends on its own
/// so a forgotten busy badge never stays up forever.
nonisolated enum BusyChoice: CaseIterable, Sendable {
    case anHour
    case fourHours
    case untilMorning

    /// When it ends, on the person's own clock.
    func end(after now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .anHour:
            now.addingTimeInterval(3_600)
        case .fourHours:
            now.addingTimeInterval(4 * 3_600)
        case .untilMorning:
            calendar.nextDate(
                after: now, matching: DateComponents(hour: CallNightCheck.endHour, minute: 0, second: 0),
                matchingPolicy: .nextTime)
        }
    }
}

/// One change to free or busy, with the phone's time of the change, so a change sent late never
/// replaces a newer one on the server.
nonisolated struct TalkStatusChange: Codable, Equatable, Sendable {
    nonisolated enum Source: String, Codable, Sendable {
        case manual
        case focus
    }

    let busy: Bool
    let until: Date?
    let source: Source
    let setAt: Date
}

/// The newest change the server has not confirmed, kept in the App Group with the account that made
/// it. A Focus filter runs in the background with little time and maybe no connection, so it saves
/// its change here first and then sends it, and the app sends anything left the next time it runs.
/// A Focus that ended never leaves the person busy on the server.
nonisolated struct TalkStatusOutbox {
    private struct Entry: Codable, Equatable {
        let accountID: String
        let change: TalkStatusChange
    }

    private static let key = "talk-status.pending"

    static var appGroup: TalkStatusOutbox {
        TalkStatusOutbox(defaults: UserDefaults(suiteName: PaeoniaAppGroup.identifier))
    }

    let defaults: UserDefaults?

    func save(_ change: TalkStatusChange, for accountID: String) {
        guard let data = try? JSONEncoder().encode(Entry(accountID: accountID, change: change)) else { return }
        defaults?.set(data, forKey: Self.key)
    }

    /// The waiting change for `accountID`. One made by another account is never sent.
    func pending(for accountID: String) -> TalkStatusChange? {
        entry.flatMap { $0.accountID == accountID ? $0.change : nil }
    }

    private var entry: Entry? {
        defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    }

    /// Signing out and leaving clear it, so a change never reaches another account.
    func clear() {
        defaults?.removeObject(forKey: Self.key)
    }

    /// Sends the change `accountID` made, and forgets it once the server took it, unless a newer one
    /// came meanwhile. A change another account made is dropped unsent. A change the server keeps
    /// refusing for good stays until the next one replaces it.
    func flush(using gateway: any MemberStatusGateway, accountID: String) async {
        guard let stored = entry else { return }
        guard stored.accountID == accountID else {
            clear()
            return
        }
        do {
            _ = try await gateway.setTalkStatus(stored.change)
            if entry == stored { clear() }
        } catch {
            // Sent again the next time the app runs.
        }
    }
}
