package nonisolated enum ProblemReportStatus: String, Codable, Sendable, CaseIterable {
    case submitted
    case investigating
    case solved
    case skipped
}
