import Foundation

/// An ask to talk that a partner left in "Just us" (`backend/convex/talk.ts`). The row's sender
/// asked. It stays open until the partner answers with a time, a call between them connects, or
/// two hours pass.
nonisolated struct ThreadChatTalk: Codable, Equatable, Hashable, Sendable {
    nonisolated enum State: String, Codable, Sendable {
        case asked
        case answered
        case expired
    }

    nonisolated enum Answer: String, Codable, Sendable {
        /// A call between them connected.
        case call
        case inTenMinutes = "in_10_min"
        case tonight
    }

    let state: State
    let expiresAt: Date
    var answer: Answer?
    /// The time the partner picked, for `inTenMinutes` and `tonight`.
    var plannedFor: Date?
    /// When the ask's alert waits for the partner's morning, that time.
    var deliverAt: Date?

    enum CodingKeys: String, CodingKey {
        case state
        case expiresAt = "expires_at"
        case answer
        case plannedFor = "planned_for"
        case deliverAt = "deliver_at"
    }

    /// Only an open ask makes the chat wait for the partner, and one whose alert waits only from its
    /// time, as on the server (`marksUnread` in `backend/convex/lib/threadSummary.ts`).
    var marksUnread: Bool { state == .asked && !waits(at: .now) }

    /// The ask's alert has not reached the partner yet, so the partner can't answer it yet.
    func waits(at now: Date) -> Bool {
        state == .asked && deliverAt.map { $0 > now } == true
    }

    /// The line outside the chat, such as on the Just us card.
    var preview: String { String(localized: .callsTalkPreview) }

    /// The row's title for the person reading it, with times on their own clock. A "Tonight" answer
    /// for the morning after the ask reached the partner says tomorrow. `askedAt` is the row's time.
    func title(
        isFromCurrentUser: Bool, partnerName: String, askedAt: Date, now: Date = .now, calendar: Calendar = .current
    ) -> String {
        if state == .answered, answer == .call {
            return String(localized: .callsTalkRowTalked)
        }
        if state == .answered, let plannedFor {
            let time = plannedFor.formatted(date: .omitted, time: .shortened)
            let isNextDay = answer == .tonight && !calendar.isDate(plannedFor, inSameDayAs: deliverAt ?? askedAt)
            return isNextDay
                ? String(localized: .callsTalkRowPlannedTomorrow(time)) : String(localized: .callsTalkRowPlanned(time))
        }
        if waits(at: now), let deliverAt {
            let time = deliverAt.formatted(date: .omitted, time: .shortened)
            return isFromCurrentUser
                ? String(localized: .callsTalkRowWaitingOwn(time))
                : String(localized: .callsTalkRowWaiting(partnerName, time))
        }
        if state == .asked {
            return isFromCurrentUser
                ? String(localized: .callsTalkRowAskedOwn) : String(localized: .callsTalkRowAsked(partnerName))
        }
        return isFromCurrentUser
            ? String(localized: .callsTalkRowExpiredOwn) : String(localized: .callsTalkRowExpired(partnerName))
    }
}
