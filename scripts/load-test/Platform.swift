import Foundation

// The load client supplies its own operation IDs. Never fall back to the phone’s keychain.
enum EncryptionKeychain {
    static func installationID() throws -> UUID { throw ContentProtectionError.wrongContext }
}

#if os(Linux)
nonisolated func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }

// Upload staging lives in the couple's state directory, the process's working directory.
nonisolated extension URL {
    static var applicationSupportDirectory: URL {
        URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    }
}
#endif
