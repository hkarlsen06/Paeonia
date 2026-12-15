import Foundation

/// The HTTP client and live feeds use the same projections. A hidden row must carry no content.
nonisolated enum DailyProtection {
    typealias Row = [String: Any]

    enum Route: String {
        case submit = "daily:submit_daily_answer"
        case submitTopic = "topics:submit_topic_answer"
        case today = "daily:get_today_daily_challenge_snapshot"
        case day = "daily:get_daily_challenge_snapshot"
        case start = "daily:start_daily_challenge_snapshot"
        case shuffle = "daily:shuffle_daily_question_snapshot"
        case history = "daily:get_daily_answer_history_details"
        case topic = "topics:get_topic"
        case chat = "dailyQuestionChat:get_daily_question_chat"
        case favorites = "favorites:get_favorite_summaries"
        case lookBack = "lookBack:get_look_back"
        case recap = "recap:get_recap_moments"
        case startDraft = "firstDay:start_first_day_draft"
        case draft = "firstDay:get_first_day_draft"
        case saveDraft = "firstDay:save_first_day_answer"
        case grant = "firstDay:grant_first_day_answer"
        case send = "letters:send_letter"
        case edit = "letters:edit_letter"
        case open = "letters:open_letter"
        case mail = "letters:get_letters"
        case olderMail = "letters:get_older_letters"
    }

    static func handles(_ path: String) -> Bool {
        Route(rawValue: path) != nil
    }

    static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        guard let route = Route(rawValue: path) else { throw ContentProtectionError.wrongContext }
        switch route {
        case .submit, .submitTopic:
            try protectAnswer(&arguments, topic: route == .submitTopic, encryption)
        case .saveDraft:
            try protectDraft(&arguments, encryption)
        case .grant:
            try protectGrant(&arguments, encryption)
        case .send, .edit:
            try protectLetter(&arguments, editing: route == .edit, encryption)
        default:
            break
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        guard let route = Route(rawValue: path) else { throw ContentProtectionError.wrongContext }
        switch route {
        case .today, .day, .start, .shuffle:
            value = try rows(value).map { try answerPage($0, encryption) }
        case .topic, .chat:
            value = try answerPage(row(value), encryption)
        case .history:
            value = try answerPage(row(value), encryption, field: "rows")
        case .favorites, .lookBack, .recap:
            value = try preview(route, value, encryption)
        case .draft, .startDraft:
            value = try draft(row(value), encryption)
        case .send, .edit, .open, .mail, .olderMail:
            value = try mail(route, row(value), encryption)
        case .submit, .submitTopic, .saveDraft, .grant:
            break
        }
    }

    static func row(_ value: Any?) throws -> Row {
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        return row
    }

    static func rows(_ value: Any?) throws -> [Row] {
        guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
        return rows
    }

    static func id(_ value: Any?) throws -> UUID {
        guard let string = value as? String, let result = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return result
    }

    static func optionalString(_ value: Any?) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let string = value as? String else { throw ContentProtectionError.malformed }
        return string
    }

    static func text(_ value: Any?) throws -> String {
        guard let string = value as? String, (1...2_000).contains(string.unicodeScalars.count) else {
            throw ContentProtectionError.malformed
        }
        return string
    }

    /// A partner can restore only the fields already released. Still verify
    /// every sibling envelope before hiding an incomplete answer or letter.
    struct HistoryRead {
        private(set) var unavailable = false

        mutating func field(_ read: () throws -> String) throws -> String? {
            do {
                return try read()
            } catch ContentProtectionError.missingKey {
                unavailable = true
                return nil
            }
        }
    }

    /// A JSON `true` or `false`, never a number standing in for one.
    static func flag(_ value: Any?) -> Bool? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }

    /// An older record its author has not yet sealed on a trusted phone. It reads as unavailable,
    /// like a missing key, so it must carry no content and nothing that would let it be opened.
    static func withheld(_ row: Row, empty: [String], absent: [String]) throws -> Row? {
        guard let marker = row["legacy_withheld"] else { return nil }
        guard flag(marker) == true, row["unreadable"] == nil, absent.allSatisfy({ row[$0] == nil }),
              empty.allSatisfy({ row[$0] == nil || row[$0] is NSNull }) else {
            throw ContentProtectionError.wrongContext
        }
        var output = row
        output["legacy_withheld"] = nil
        output["unreadable"] = true
        return output
    }

    static func open(
        _ value: Any?, binding: ContentBinding, author: UUID, encryption: PaeoniaEncryption
    ) throws -> String {
        guard let wire = value as? String, wire.utf8.count <= 12_000 else { throw ContentProtectionError.malformed }
        return try text(encryption.openText(wire, for: binding, author: author))
    }
}
