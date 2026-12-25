package nonisolated enum AuthProvider: String, Codable, Equatable, Sendable {
    case apple
    case google
    case email
    case development
    case unknown
}
