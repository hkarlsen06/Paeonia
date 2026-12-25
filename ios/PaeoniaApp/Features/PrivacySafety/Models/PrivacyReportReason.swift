package nonisolated enum PrivacyReportReason: String, CaseIterable, Codable, Hashable, Sendable {
    case harassment
    case abuse
    case threat
    case sexualContent = "sexual_content"
    case hate
    case privacy
    case impersonation
    case selfHarm = "self_harm"
    case spam
    case other
}
