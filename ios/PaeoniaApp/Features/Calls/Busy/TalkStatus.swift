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

/// How long the person shows as busy when they set it by hand.
nonisolated enum BusyChoice: CaseIterable, Sendable {
    case anHour
    case untilMorning
    case untilTurnedOff

    /// When it ends, on the person's own clock. Nil for until turned off.
    func end(after now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .anHour:
            now.addingTimeInterval(3_600)
        case .untilMorning:
            calendar.nextDate(
                after: now, matching: DateComponents(hour: CallNightCheck.endHour, minute: 0, second: 0),
                matchingPolicy: .nextTime)
        case .untilTurnedOff:
            nil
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

/// The newest change the server has not confirmed, kept in the App Group. A Focus filter runs in the
/// background with little time and maybe no connection, so it saves its change here first and
/// then sends it, and the app sends anything left the next time it runs. A Focus that ended never
/// leaves the person busy on the server.
nonisolated enum TalkStatusOutbox {
    private static let key = "talk-status.pending"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: PaeoniaAppGroup.identifier) }

    static func save(_ change: TalkStatusChange) {
        guard let data = try? JSONEncoder().encode(change) else { return }
        defaults?.set(data, forKey: key)
    }

    static var pending: TalkStatusChange? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(TalkStatusChange.self, from: $0) }
    }

    /// Signing out and leaving clear it, so a change never reaches another account.
    static func clear() {
        defaults?.removeObject(forKey: key)
    }

    /// Sends the waiting change, and forgets it once the server took it, unless a newer one came
    /// meanwhile. A change the server keeps refusing for good stays until the next one replaces it.
    static func flush(using gateway: any MemberStatusGateway) async {
        guard let change = pending else { return }
        do {
            _ = try await gateway.setTalkStatus(change)
            if pending == change { clear() }
        } catch {
            // Sent again the next time the app runs.
        }
    }
}
