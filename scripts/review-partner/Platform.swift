import Foundation

// The review client supplies its own operation IDs. Never fall back to the phone’s keychain.
enum EncryptionKeychain {
    static func installationID() throws -> UUID { throw ContentProtectionError.wrongContext }
}

#if os(Linux)
nonisolated func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }

nonisolated extension URL {
    static var applicationSupportDirectory: URL { URL(filePath: "/state", directoryHint: .isDirectory) }
}
#endif
