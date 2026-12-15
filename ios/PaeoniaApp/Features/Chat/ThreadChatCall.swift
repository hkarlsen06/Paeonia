import Foundation

/// A call between the partners, which the server writes into "Just us" when the call ends.
nonisolated struct ThreadChatCall: Codable, Equatable, Hashable, Sendable {
    nonisolated enum Outcome: String, Codable, Sendable {
        /// Nobody answered, the partner declined, or the caller gave up.
        case missed
        case completed
    }

    /// Why a missed call's ring stopped. The server tells only the person called, so the caller
    /// cannot tell a decline from a ring that ran out.
    nonisolated enum End: String, Codable, Sendable {
        case declined
        /// The callee's phone rang but could not take the call, such as with the microphone refused.
        case couldNotAnswer = "could_not_answer"
        case canceled
        case timedOut = "timed_out"
        /// No phone of the callee's could ring. Only the callee reads it.
        case unreachable
        /// The caller signed out or left the relationship while it rang.
        case left
    }

    /// A daily question answered during this call, shown as a chip on the call card.
    nonisolated struct DailyQuestion: Codable, Equatable, Hashable, Sendable {
        let instanceID: UUID
        let questionID: UUID
        let shortPromptEN: String
        let shortPromptNB: String
        let bothAnswered: Bool

        enum CodingKeys: String, CodingKey {
            case instanceID = "instance_id"
            case questionID = "question_id"
            case shortPromptEN = "short_prompt_en"
            case shortPromptNB = "short_prompt_nb"
            case bothAnswered = "both_answered"
        }

        func shortPrompt(for locale: Locale) -> String {
            let code = locale.language.languageCode?.identifier
            return code == "nb" || code == "no" ? shortPromptNB : shortPromptEN
        }
    }

    let outcome: Outcome
    /// How long a completed call lasted.
    let durationSeconds: Int?
    /// Nil on a completed call and on the person's own call.
    var end: End?
    /// The call started as a video call.
    let isVideo: Bool
    /// A completed call ended by itself in sleep mode, on its timer or after a drop.
    let asleep: Bool
    /// The memory holding photos taken during this call. Only set by `get_thread_messages`.
    let memoryID: UUID?
    /// Up to three usable photo asset ids taken during this call.
    let photoMediaAssetIDs: [UUID]
    /// Games played during this call, in the order they were played.
    let games: [GameKind]
    /// The daily question answered during this call, if any.
    let dailyQuestion: DailyQuestion?

    init(
        outcome: Outcome,
        durationSeconds: Int?,
        end: End? = nil,
        isVideo: Bool = false,
        asleep: Bool = false,
        memoryID: UUID? = nil,
        photoMediaAssetIDs: [UUID] = [],
        games: [GameKind] = [],
        dailyQuestion: DailyQuestion? = nil
    ) {
        self.outcome = outcome
        self.durationSeconds = durationSeconds
        self.end = end
        self.isVideo = isVideo
        self.asleep = asleep
        self.memoryID = memoryID
        self.photoMediaAssetIDs = photoMediaAssetIDs
        self.games = games
        self.dailyQuestion = dailyQuestion
    }

    enum CodingKeys: String, CodingKey {
        case outcome
        case durationSeconds = "duration_seconds"
        case end
        case isVideo = "is_video"
        case asleep
        case memoryID = "memory_id"
        case photoMediaAssetIDs = "photo_media_asset_ids"
        case games
        case dailyQuestion = "daily_question"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        durationSeconds = try container.decodeIfPresent(Int.self, forKey: .durationSeconds)
        end = try container.decodeIfPresent(End.self, forKey: .end)
        // The chat cache on the phone holds calls saved without the key, next to messages that
        // still wait to send, and a failed decode would lose them.
        isVideo = try container.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        asleep = try container.decodeIfPresent(Bool.self, forKey: .asleep) ?? false
        memoryID = try container.decodeIfPresent(UUID.self, forKey: .memoryID)
        photoMediaAssetIDs = try container.decodeIfPresent([UUID].self, forKey: .photoMediaAssetIDs) ?? []
        let rawGames = try container.decodeIfPresent([String].self, forKey: .games) ?? []
        games = rawGames.compactMap(GameKind.init(rawValue:))
        dailyQuestion = try container.decodeIfPresent(DailyQuestion.self, forKey: .dailyQuestion)
    }

    /// Whether the call row grows into a card with photos, games or a daily question.
    var hasCardContent: Bool {
        outcome == .completed && (!photoMediaAssetIDs.isEmpty || !games.isEmpty || dailyQuestion != nil)
    }

    /// The person reading the row declined this call themselves.
    var wasDeclinedHere: Bool {
        outcome == .missed && end == .declined
    }

    /// A call from the partner that marks the chat unread: one the person missed. A finished call
    /// and one they declined wait for nobody.
    var marksUnread: Bool {
        outcome == .missed && !wasDeclinedHere
    }

    /// The line outside the chat, such as on the Just us card: "Missed call", "Declined call" or
    /// "Call", and "Missed video call" or "Video call" for a video call.
    var preview: String {
        switch outcome {
        case .missed:
            if wasDeclinedHere {
                String(localized: .callsRowDeclined)
            } else {
                String(localized: isVideo ? .callsRowMissedVideo : .callsRowMissed)
            }
        case .completed: String(localized: isVideo ? .callsRowVideoCall : .callsRowCall)
        }
    }

    /// The row's title for the person reading it: "Missed call" from the partner, "Declined call"
    /// when they declined it, "No answer" for their own call, and "Call · 12 min" for one that
    /// was answered. A video call says "Missed video call" and "Video call · 12 min". A call that
    /// ended by itself in sleep mode says "Call · 7 hr, 12 min · ended while you slept".
    func title(isFromCurrentUser: Bool) -> String {
        switch outcome {
        case .missed:
            return isFromCurrentUser ? String(localized: .callsRowNoAnswer) : preview
        case .completed:
            guard let durationSeconds else { return preview }
            let length = Self.length(seconds: durationSeconds)
            if asleep {
                return String(
                    localized: isVideo ? .callsRowVideoCallLengthAsleep(length) : .callsRowCallLengthAsleep(length))
            }
            return String(localized: isVideo ? .callsRowVideoCallLength(length) : .callsRowCallLength(length))
        }
    }

    /// The row's icon: an arrow out for the person's own missed call, an arrow in for the
    /// partner's, and a phone or a camera for one that was answered.
    func symbol(isFromCurrentUser: Bool) -> String {
        switch outcome {
        case .missed: isFromCurrentUser ? "phone.arrow.up.right" : "phone.arrow.down.left"
        case .completed: isVideo ? "video.fill" : "phone.fill"
        }
    }

    /// "12 min", "45 sec", or "1 hr, 5 min", in the person's language.
    static func length(seconds: Int) -> String {
        let duration = Duration.seconds(max(0, seconds))
        return seconds < 60
            ? duration.formatted(.units(allowed: [.seconds], width: .abbreviated))
            : duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
