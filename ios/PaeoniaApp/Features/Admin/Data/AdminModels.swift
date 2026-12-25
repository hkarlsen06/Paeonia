import Foundation

/// One row of the admin user list (`admin:search_users`).
package nonisolated struct AdminUserSummary: Decodable, Equatable, Identifiable, Sendable {
    package let userID: UUID
    package let displayName: String?
    package let authProvider: AuthProvider
    package let isAdmin: Bool
    let bannedAt: Date?

    package var id: UUID { userID }
    package var isBanned: Bool { bannedAt != nil }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case displayName = "display_name"
        case authProvider = "auth_provider"
        case isAdmin = "is_admin"
        case bannedAt = "banned_at"
    }
}

/// One user for the admin detail screen (`admin:get_user`). Account facts only.
package nonisolated struct AdminUserDetail: Decodable, Equatable, Identifiable, Sendable {
    package let userID: UUID
    package let displayName: String?
    package let authProvider: AuthProvider
    package let createdAt: Date
    package let isAdmin: Bool
    let bannedAt: Date?
    let isSelf: Bool
    let banReason: String?
    let bannedByDisplayName: String?
    package let onboardingCompletedAt: Date?
    package let timeZoneID: String?
    package let isEntitled: Bool
    /// A date (`yyyy-MM-dd`) or an ISO timestamp, depending on how the couple started.
    let pairedSince: String?
    package let partnerUserID: UUID?
    package let partnerDisplayName: String?
    let reportsAgainstCount: Int
    let reportsByCount: Int

    package var id: UUID { userID }
    package var isBanned: Bool { bannedAt != nil }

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
        case pairedSince = "paired_since"
        case partnerUserID = "partner_user_id"
        case partnerDisplayName = "partner_display_name"
        case reportsAgainstCount = "reports_against_count"
        case reportsByCount = "reports_by_count"
    }
}

/// One admin action (`admin:get_audit_log`). Either an admin or a command-line
/// operator did it.
package nonisolated struct AdminAuditEntry: Decodable, Equatable, Identifiable, Sendable {
    package enum Action: String, Decodable, Equatable, Sendable {
        case userBanned = "user_banned"
        case userUnbanned = "user_unbanned"
        /// The target is the person who sent the report or the request.
        case reportClosed = "report_closed"
        case correctionRequestClosed = "correction_request_closed"
        /// The target is the person who sent the problem report.
        case problemReportUpdated = "problem_report_updated"
        /// An action this app version does not know.
        case other

        package init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .other
        }
    }

    package let id: UUID
    package let action: Action
    let adminDisplayName: String?
    let operatorIdentifier: String?
    let targetUserID: UUID
    let targetDisplayName: String?
    package let reason: String?
    package let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case action
        case adminDisplayName = "admin_display_name"
        case operatorIdentifier = "operator_identifier"
        case targetUserID = "target_user_id"
        case targetDisplayName = "target_display_name"
        case reason
        case createdAt = "created_at"
    }
}

nonisolated struct AdminStatus: Decodable, Equatable, Sendable {
    package let isAdmin: Bool

    enum CodingKeys: String, CodingKey {
        case isAdmin = "is_admin"
    }
}

/// One report nobody has acted on yet (`admin:list_open_reports`): who reported whom, why and
/// when, with the note the reporter wrote to Paeonia. Never what was reported.
package nonisolated struct AdminOpenReport: Decodable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let reasonCode: String
    package let note: String?
    package let reporterUserID: UUID
    package let reporterDisplayName: String?
    package let reportedUserID: UUID
    package let reportedDisplayName: String?
    package let createdAt: Date

    package init(
        id: UUID,
        reasonCode: String,
        note: String?,
        reporterUserID: UUID,
        reporterDisplayName: String?,
        reportedUserID: UUID,
        reportedDisplayName: String?,
        createdAt: Date
    ) {
        self.id = id
        self.reasonCode = reasonCode
        self.note = note
        self.reporterUserID = reporterUserID
        self.reporterDisplayName = reporterDisplayName
        self.reportedUserID = reportedUserID
        self.reportedDisplayName = reportedDisplayName
        self.createdAt = createdAt
    }

    /// Nil for a reason this app version does not know.
    package var reason: PrivacyReportReason? { PrivacyReportReason(rawValue: reasonCode) }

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
package nonisolated enum AdminOpenCase: Equatable, Identifiable, Sendable {
    case report(UUID)
    case correctionRequest(UUID)

    package var id: UUID {
        switch self {
        case let .report(id), let .correctionRequest(id): id
        }
    }
}

/// One open request to have something corrected (`admin:list_open_correction_requests`), with
/// what the person wrote.
package nonisolated struct AdminCorrectionRequest: Decodable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let userID: UUID
    package let userDisplayName: String?
    package let requesterNote: String?
    package let requestedAt: Date

    package init(id: UUID, userID: UUID, userDisplayName: String?, requesterNote: String?, requestedAt: Date) {
        self.id = id
        self.userID = userID
        self.userDisplayName = userDisplayName
        self.requesterNote = requesterNote
        self.requestedAt = requestedAt
    }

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
package nonisolated struct AdminProblemReport: Decodable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let status: ProblemReportStatus
    package let message: String
    /// The facts the app added, by their server key, such as `app_version`.
    package let diagnostics: [String: AdminDiagnosticValue]
    package let reply: String?
    package let userID: UUID
    package let userDisplayName: String?
    package let screenshotCount: Int
    package let createdAt: Date

    package init(
        id: UUID,
        status: ProblemReportStatus,
        message: String,
        diagnostics: [String: AdminDiagnosticValue],
        reply: String?,
        userID: UUID,
        userDisplayName: String?,
        screenshotCount: Int,
        createdAt: Date
    ) {
        self.id = id
        self.status = status
        self.message = message
        self.diagnostics = diagnostics
        self.reply = reply
        self.userID = userID
        self.userDisplayName = userDisplayName
        self.screenshotCount = screenshotCount
        self.createdAt = createdAt
    }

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
package nonisolated enum AdminDiagnosticValue: Decodable, Equatable, Sendable, CustomStringConvertible {
    case text(String)
    case flag(Bool)

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    package var description: String {
        switch self {
        case let .text(text): text
        case let .flag(flag): flag ? "yes" : "no"
        }
    }
}

/// A link to one of a problem report's screenshots (`admin:get_problem_report_screenshots`),
/// valid for 15 minutes.
package nonisolated struct AdminProblemReportScreenshot: Decodable, Equatable, Identifiable, Sendable {
    package let mediaAssetID: UUID
    package let signedURL: URL
    package let width: Int?
    package let height: Int?

    package var id: UUID { mediaAssetID }

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case signedURL = "signed_url"
        case width
        case height
    }
}
