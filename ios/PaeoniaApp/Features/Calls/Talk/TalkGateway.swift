import Foundation

/// The server calls behind "Want to talk?" (`backend/convex/talk.ts`).
nonisolated protocol TalkGateway: Sendable {
    /// Asks the partner to talk, with the alert at `deliverAt` when given, such as the partner's
    /// morning. Sending the same id again changes nothing, and an ask that is still open comes back
    /// instead of a new one.
    func ask(messageID: UUID, deliverAt: Date?) async throws
    /// Answers the partner's open ask with a time.
    func answer(messageID: UUID, with answer: TalkAnswer) async throws
}

/// How the person answers an ask to talk from its row or its notification. "Now" is a call, so it
/// is not here.
nonisolated enum TalkAnswer: Equatable, Sendable {
    case inTenMinutes
    /// A time the person picked on their own clock.
    case tonight(Date)
}

nonisolated struct LiveTalkGateway: TalkGateway {
    /// Nil uses the app's shared client.
    private let client: PaeoniaConvexClient?

    init(client: PaeoniaConvexClient? = nil) {
        self.client = client
    }

    func ask(messageID: UUID, deliverAt: Date?) async throws {
        let client = try client ?? PaeoniaConvexClientProvider.shared.client()
        try await client.mutation("talk:ask_to_talk", args: AskRequest(
            messageID: messageID.uuidString.lowercased(), deliverAt: deliverAt?.formatted(.iso8601)))
    }

    func answer(messageID: UUID, with answer: TalkAnswer) async throws {
        let client = try client ?? PaeoniaConvexClientProvider.shared.client()
        let request = switch answer {
        case .inTenMinutes:
            AnswerRequest(messageID: messageID.uuidString.lowercased(), answer: "in_10_min", plannedFor: nil)
        case let .tonight(date):
            AnswerRequest(
                messageID: messageID.uuidString.lowercased(), answer: "tonight",
                plannedFor: date.formatted(.iso8601))
        }
        try await client.mutation("talk:answer_talk", args: request)
    }
}

nonisolated private struct AskRequest: Encodable {
    let messageID: String
    let deliverAt: String?

    enum CodingKeys: String, CodingKey {
        case messageID = "p_message_id"
        case deliverAt = "p_deliver_at"
    }
}

nonisolated private struct AnswerRequest: Encodable {
    let messageID: String
    let answer: String
    let plannedFor: String?

    enum CodingKeys: String, CodingKey {
        case messageID = "p_message_id"
        case answer = "p_answer"
        case plannedFor = "p_planned_for"
    }
}
