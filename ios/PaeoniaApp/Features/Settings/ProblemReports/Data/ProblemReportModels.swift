import Foundation

/// Where a problem report stands (`problem_reports.status` in `backend/convex/schema.ts`).
/// `submitted` and `investigating` still wait for the developer.
nonisolated enum ProblemReportStatus: String, Codable, Sendable, CaseIterable {
    case submitted
    case investigating
    case solved
    case skipped
}

/// One report `problemReports:list_my_problem_reports` returns.
nonisolated struct ProblemReport: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let message: String
    let status: ProblemReportStatus
    /// What the developer wrote back, if anything.
    let reply: String?
    /// False until this person has opened their reports since the reply came.
    let replySeen: Bool
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case message
        case status
        case reply
        case replySeen = "reply_seen"
        case createdAt = "created_at"
    }
}

/// A screenshot ready to send: a clean JPEG with no place, time or camera details.
nonisolated struct ProblemReportScreenshot: Identifiable, Sendable {
    let id: UUID
    let photo: CleanPhoto
    /// Kept across retries, so an upload that reached the server is not made twice.
    let reserve: SyncClientOperation
    let finalize: SyncClientOperation
}

nonisolated extension MediaUpload {
    /// A screenshot for a problem report. The report id is the client's, and the report names
    /// its screenshots when it is sent.
    static func problemReportScreenshot(reportID: UUID, width: Int, height: Int) -> MediaUpload {
        MediaUpload(
            parentKind: "problem_report",
            parentID: reportID,
            purpose: "problem_report_screenshot",
            mediaType: "image",
            mimeType: "image/jpeg",
            fileExtension: "jpg",
            width: width,
            height: height
        )
    }
}
