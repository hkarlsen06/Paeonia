import Foundation

/// One row of the admin user list (`admin:search_users`).
nonisolated struct AdminUserSummary: Decodable, Equatable, Identifiable, Sendable {
    let userID: UUID
    let displayName: String?
    let authProvider: AuthProvider
    let createdAt: Date
    let isAdmin: Bool
    let bannedAt: Date?

    var id: UUID { userID }
    var isBanned: Bool { bannedAt != nil }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case authProvider = "auth_provider"
        case createdAt = "created_at"
        case isAdmin = "is_admin"
        case bannedAt = "banned_at"
    }
}

/// One user for the admin detail screen (`admin:get_user`). Account facts only.
nonisolated struct AdminUserDetail: Decodable, Equatable, Identifiable, Sendable {
    let userID: UUID
    let displayName: String?
    let authProvider: AuthProvider
    let createdAt: Date
    let isAdmin: Bool
    let bannedAt: Date?
    let isSelf: Bool
    let banReason: String?
    let bannedByDisplayName: String?
    let onboardingCompletedAt: Date?
    let timeZoneID: String?
    let isEntitled: Bool
    let coupleID: UUID?
    /// A date (`yyyy-MM-dd`) or an ISO timestamp, depending on how the couple started.
    let pairedSince: String?
    let partnerUserID: UUID?
    let partnerDisplayName: String?
    let reportsAgainstCount: Int
    let reportsByCount: Int

    var id: UUID { userID }
    var isBanned: Bool { bannedAt != nil }

    /// The server refuses to ban yourself or an admin, so the screen offers no ban
    /// for them. Someone who is already banned is not banned again.
    var canBan: Bool { !isSelf && !isAdmin && !isBanned }
    /// A banned person can always be unbanned.
    var canUnban: Bool { isBanned }

    var pairedSinceDate: Date? {
        guard let pairedSince else {
            return nil
        }
        if let day = try? PairingStartDate(rawValue: pairedSince) {
            return day.date()
        }
        return try? Date(pairedSince, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case authProvider = "auth_provider"
        case createdAt = "created_at"
        case isAdmin = "is_admin"
        case bannedAt = "banned_at"
        case isSelf = "is_self"
        case banReason = "ban_reason"
        case bannedByDisplayName = "banned_by_display_name"
        case onboardingCompletedAt = "onboarding_completed_at"
        case timeZoneID = "time_zone_id"
        case isEntitled = "is_entitled"
        case coupleID = "couple_id"
        case pairedSince = "paired_since"
        case partnerUserID = "partner_user_id"
        case partnerDisplayName = "partner_display_name"
        case reportsAgainstCount = "reports_against_count"
        case reportsByCount = "reports_by_count"
    }
}

/// One admin action (`admin:get_audit_log`). Either an admin or a command-line
/// operator did it.
nonisolated struct AdminAuditEntry: Decodable, Equatable, Identifiable, Sendable {
    enum Action: String, Decodable, Equatable, Sendable {
        case userBanned = "user_banned"
        case userUnbanned = "user_unbanned"
        /// The target is the person who sent the report or the request.
        case reportClosed = "report_closed"
        case correctionRequestClosed = "correction_request_closed"
        /// The target is the person who sent the problem report.
        case problemReportUpdated = "problem_report_updated"
        /// An action this app version does not know.
        case other

        init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .other
        }
    }

    let id: UUID
    let action: Action
    let adminUserID: UUID?
    let adminDisplayName: String?
    let operatorIdentifier: String?
    let targetUserID: UUID
    let targetDisplayName: String?
    let reason: String?
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case action
        case adminUserID = "admin_user_id"
        case adminDisplayName = "admin_display_name"
        case operatorIdentifier = "operator_identifier"
        case targetUserID = "target_user_id"
        case targetDisplayName = "target_display_name"
        case reason
        case createdAt = "created_at"
    }
}

nonisolated struct AdminStatus: Decodable, Equatable, Sendable {
    let isAdmin: Bool

    enum CodingKeys: String, CodingKey {
        case isAdmin = "is_admin"
    }
}

/// One report nobody has acted on yet (`admin:list_open_reports`): who reported whom, why and
/// when, with the note the reporter wrote to Paeonia. Never what was reported.
nonisolated struct AdminOpenReport: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let reasonCode: String
    let note: String?
    let reporterUserID: UUID
    let reporterDisplayName: String?
    let reportedUserID: UUID
    let reportedDisplayName: String?
    let createdAt: Date

    /// Nil for a reason this app version does not know.
    var reason: PrivacyReportReason? { PrivacyReportReason(rawValue: reasonCode) }

    enum CodingKeys: String, CodingKey {
        case id
        case reasonCode = "reason"
        case note
        case reporterUserID = "reporter_user_id"
        case reporterDisplayName = "reporter_display_name"
        case reportedUserID = "reported_user_id"
        case reportedDisplayName = "reported_display_name"
        case createdAt = "created_at"
    }
}

/// An open report or correction request, named by its ID, for the call that closes it.
nonisolated enum AdminOpenCase: Equatable, Identifiable, Sendable {
    case report(UUID)
    case correctionRequest(UUID)

    var id: UUID {
        switch self {
        case let .report(id), let .correctionRequest(id): id
        }
    }
}

/// One open request to have something corrected (`admin:list_open_correction_requests`), with
/// what the person wrote.
nonisolated struct AdminCorrectionRequest: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let userID: UUID
    let userDisplayName: String?
    let requesterNote: String?
    let requestedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case userDisplayName = "user_display_name"
        case requesterNote = "requester_note"
        case requestedAt = "requested_at"
    }
}

/// One problem report that waits for the developer (`admin:list_open_problem_reports`): what the
/// person wrote, what the app added about their phone, and any reply so far.
nonisolated struct AdminProblemReport: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let status: ProblemReportStatus
    let message: String
    /// The facts the app added, by their server key, such as `app_version`.
    let diagnostics: [String: AdminDiagnosticValue]
    let reply: String?
    let userID: UUID
    let userDisplayName: String?
    let screenshotCount: Int
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case status
        case message
        case diagnostics
        case reply
        case userID = "user_id"
        case userDisplayName = "user_display_name"
        case screenshotCount = "screenshot_count"
        case createdAt = "created_at"
    }
}

/// One diagnostics value: text, or a yes or no.
nonisolated enum AdminDiagnosticValue: Decodable, Equatable, Sendable, CustomStringConvertible {
    case text(String)
    case flag(Bool)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    var description: String {
        switch self {
        case let .text(text): text
        case let .flag(flag): flag ? "yes" : "no"
        }
    }
}

/// A link to one of a problem report's screenshots (`admin:get_problem_report_screenshots`),
/// valid for 15 minutes.
nonisolated struct AdminProblemReportScreenshot: Decodable, Equatable, Identifiable, Sendable {
    let mediaAssetID: UUID
    let signedURL: URL
    let width: Int?
    let height: Int?

    var id: UUID { mediaAssetID }

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case signedURL = "signed_url"
        case width
        case height
    }
}
