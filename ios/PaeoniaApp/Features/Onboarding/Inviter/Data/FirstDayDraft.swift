import Foundation

/// What the inviter has made for their partner while waiting for them to join, as
/// `firstDay:start_first_day_draft` and `firstDay:get_first_day_draft` return it. When the
/// partner joins, the server turns it into the couple's first day.
nonisolated struct FirstDayDraft: Decodable, Equatable, Sendable {
    let startedOn: String?
    /// Nil until the server has picked the question.
    var question: FirstDayQuestion?
    let drawing: FirstDayDrawingReference?
    /// Only the device can say that a saved drawing is present but its archive is missing.
    var drawingUnreadable: Bool?

    var hasAnswered: Bool {
        question?.answerText != nil
    }

    enum CodingKeys: String, CodingKey {
        case startedOn = "started_on"
        case question
        case drawing
        case drawingUnreadable = "drawing_unreadable"
    }
}

/// Its presence distinguishes a retry expecting no drawing from an explicit replacement.
nonisolated struct FirstDayDrawingPrecondition: Codable, Equatable, Sendable {
    let revisionID: UUID?

    init(_ draft: FirstDayDraft?) throws {
        guard draft?.drawingUnreadable != true else { throw ContentProtectionError.missingKey }
        revisionID = draft?.drawing?.revisionID
    }

    enum CodingKeys: String, CodingKey {
        case revisionID = "p_expected_revision"
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(revisionID, forKey: .revisionID)
    }
}

/// The inviter's first daily question, with their saved answer. When the partner joins,
/// it becomes the couple's question for their first day, and the partner answers it too.
nonisolated struct FirstDayQuestion: Decodable, Equatable, Identifiable, Sendable {
    let questionVersionID: UUID
    let promptEN: String
    let promptNB: String
    var answerText: String?
    var unreadable: Bool?

    var id: UUID { questionVersionID }

    /// The prompt in the app's language, picked the way the daily questions pick it.
    func prompt(for locale: Locale) -> String {
        let languageCode = locale.language.languageCode?.identifier
        return languageCode == "nb" || languageCode == "no" ? promptNB : promptEN
    }

    enum CodingKeys: String, CodingKey {
        case questionVersionID = "question_version_id"
        case promptEN = "prompt_en"
        case promptNB = "prompt_nb"
        case answerText = "answer_text"
        case unreadable
    }
}

/// The drawing the draft holds. The owner downloads it through a signed URL.
nonisolated struct FirstDayDrawingReference: Decodable, Equatable, Sendable {
    let mediaAssetID: UUID
    let revisionID: UUID

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case revisionID = "revision_id"
    }
}
