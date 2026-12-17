import Foundation

/// One result may contain several independently signed choices. Check them
/// all, even when an earlier choice belongs to a key lost in a reset.
nonisolated final class GameHistoryRead {
    let encryption: PaeoniaEncryption
    private let generation: UInt64
    private var unavailable = false

    init(_ encryption: PaeoniaEncryption) {
        self.encryption = encryption
        generation = encryption.accessGeneration
    }

    func open(_ wire: String, for binding: ContentBinding, author: UUID) throws -> Data? {
        try field(wire) { try encryption.open(wire, for: binding, author: author) }
    }

    private func field<T>(_ wire: String, _ read: () throws -> T) throws -> T? {
        do {
            return try read()
        } catch ContentProtectionError.missingKey {
            // open verifies the binding, signature and author before looking
            // up the key. A missing *current* relationship key is an error.
            let identity = try encryption.requireIdentity()
            let header = try encryption.inspect(wire)
            if header.binding.audience != .personal {
                guard let epoch = identity.epochID, header.epoch != epoch else {
                    throw ContentProtectionError.missingKey
                }
            }
            unavailable = true
            return nil
        }
    }

    func text(_ wire: String, for binding: ContentBinding, author: UUID) throws -> String? {
        try field(wire) { try encryption.openText(wire, for: binding, author: author) }
    }

    func description(_ wire: String, object: UUID, author: UUID) throws -> String? {
        try field(wire) {
            try MediaDescriptionProtection.open(wire, object: object, author: author, encryption: encryption)
        }
    }

    func requireComplete() throws {
        guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
        guard !unavailable else { throw ContentProtectionError.missingKey }
    }

    /// Only disposable previews and finished results can disappear. In an
    /// active turn, absence could let the player replace an existing choice.
    func result<T>(_ value: T, finished: Bool = true) throws -> T? {
        if finished, unavailable {
            guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
            return nil
        }
        try requireComplete()
        return value
    }
}
