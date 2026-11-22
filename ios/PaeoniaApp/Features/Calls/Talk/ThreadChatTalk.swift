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

    enum CodingKeys: String, CodingKey {
        case state
        case expiresAt = "expires_at"
        case answer
        case plannedFor = "planned_for"
    }

    /// Only an open ask makes the chat wait for the partner, as on the server (`marksUnread` in
    /// `backend/convex/lib/threadSummary.ts`).
    var marksUnread: Bool { state == .asked }

    /// The line outside the chat, such as on the Just us card.
    var preview: String { String(localized: .callsTalkPreview) }

    /// The row's title for the person reading it, with times on their own clock.
    func title(isFromCurrentUser: Bool, partnerName: String) -> String {
        if state == .answered, answer == .call {
            return String(localized: .callsTalkRowTalked)
        }
        if state == .answered, let plannedFor {
            return String(localized: .callsTalkRowPlanned(plannedFor.formatted(date: .omitted, time: .shortened)))
        }
        if state == .asked {
            return isFromCurrentUser
                ? String(localized: .callsTalkRowAskedOwn) : String(localized: .callsTalkRowAsked(partnerName))
        }
        return isFromCurrentUser
            ? String(localized: .callsTalkRowExpiredOwn) : String(localized: .callsTalkRowExpired(partnerName))
    }
}
