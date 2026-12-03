import Foundation

/// A `together` message: `{"type": "together", "what": "question"}`, `"what": "topic", "topic": "<key>"`,
/// `"what": "round", "topic": "<key>", "question_id": "<id>"`, `"what": "memory", "memory_id": "<id>"`,
/// `"what": "drawing"` or `"what": "games"`.
/// A topic key longer than `CallTogether.maxTopicKeyLength` is refused.
nonisolated extension CallSignal {
    static func decodeTogether(from container: KeyedDecodingContainer<CodingKeys>) throws -> CallTogether {
        let what = try container.decode(String.self, forKey: .together)
        switch what {
        case "question":
            return .question
        case "topic":
            return try .topic(key: decodeTopicKey(from: container))
        case "round":
            return try .round(TopicRound(
                topicKey: decodeTopicKey(from: container),
                questionID: container.decode(UUID.self, forKey: .questionID)
            ))
        case "memory":
            return try .memory(id: container.decode(UUID.self, forKey: .memoryID))
        case "drawing":
            return .drawing
        case "games":
            return .games
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .together, in: container, debugDescription: "Unknown together \(what)")
        }
    }

    private static func decodeTopicKey(from container: KeyedDecodingContainer<CodingKeys>) throws -> String {
        let key = try container.decode(String.self, forKey: .topic)
        guard !key.isEmpty, key.count <= CallTogether.maxTopicKeyLength else {
            throw DecodingError.dataCorruptedError(forKey: .topic, in: container, debugDescription: "Bad topic key")
        }
        return key
    }

    static func encode(
        _ together: CallTogether, to container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        switch together {
        case .question:
            try container.encode("question", forKey: .together)
        case let .topic(key):
            try container.encode("topic", forKey: .together)
            try container.encode(key, forKey: .topic)
        case let .round(round):
            try container.encode("round", forKey: .together)
            try container.encode(round.topicKey, forKey: .topic)
            try container.encode(round.questionID, forKey: .questionID)
        case let .memory(id):
            try container.encode("memory", forKey: .together)
            try container.encode(id, forKey: .memoryID)
        case .drawing:
            try container.encode("drawing", forKey: .together)
        case .games:
            try container.encode("games", forKey: .together)
        }
    }
}
