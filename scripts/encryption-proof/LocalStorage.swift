import Foundation

nonisolated struct LocalStorage: EncryptionStorage, PrivateInvitationRemoving {
    let base: URL
    let install: String

    private func folder(_ sync: Bool) -> URL {
        base.appending(path: sync ? "test-cloud" : install)
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        let file = folder(synchronized).appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        let directory = folder(synchronized)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try value.write(to: directory.appending(path: name), options: .withoutOverwriting)
    }

    func names(synchronized: Bool) throws -> [String] {
        let path = folder(synchronized).path
        if !FileManager.default.fileExists(atPath: path) { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    func removePrivateInvitationItem(named name: String) throws {
        guard EncryptionInvitationStore.isCredential(name), !name.contains("/") else {
            throw ContentProtectionError.wrongContext
        }
        let item = folder(false).appending(path: name)
        if FileManager.default.fileExists(atPath: item.path) { try FileManager.default.removeItem(at: item) }
    }
}
