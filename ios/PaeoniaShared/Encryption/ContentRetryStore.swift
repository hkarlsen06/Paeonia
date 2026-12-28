import CryptoKit
import Foundation
import Synchronization

/// A send can seal several fields. Keep their exact disk revisions until the
/// caller has recorded success. Cancellation and a lost reply keep every entry.
package nonisolated final class ContentRetryBatch: Sendable {
    @TaskLocal package static var current: ContentRetryBatch?
    package let operation: UUID?
    private let removals = Mutex<[URL: @Sendable () -> Void]>([:])

    package init(operation: UUID? = nil) {
        self.operation = operation
    }

    package func remember(_ url: URL, remove: @escaping @Sendable () -> Void) {
        removals.withLock { $0[url] = remove }
    }

    package func finish() {
        let pending = removals.withLock { value in
            defer { value.removeAll() }
            return value
        }
        for remove in pending.values { remove() }
    }
}

/// The logical operation owns the ciphertext across process restarts. A different
/// device, membership or version must never silently resubmit an old operation.
package nonisolated struct ContentRetryStore: Sendable {
    package let directory: URL

    private struct Entry: Codable {
        let commitment: Data
        let wire: String
        // A private field of a shared operation carries no epoch on the
        // wire. The local commitment remembers which receipt can release it.
        var sourceEpoch: UUID?
        // Local queue metadata only. A receipt lookup may stop a write
        // without reopening the individual seals left by an earlier run.
        var operation: UUID?
    }

    package static var application: ContentRetryStore {
        ContentRetryStore(directory: URL.applicationSupportDirectory.appending(path: "SealedOperations"))
    }

    package func seal(
        _ data: Data, header: SealedContentHeader, using session: EncryptionSession, grant: Bool = false,
        operation: UUID? = nil, remember: (URL, Data) -> Void = { _, _ in }
    ) throws -> String {
        let url = try location(
            author: header.author, binding: header.binding, grant: grant ? header.encoded : nil, operation: operation
        )
        let key = Self.retryKey(session.archiveKey, header: header)
        if FileManager.default.fileExists(atPath: url.path),
           let existing = try read(url, data: data, session: session, header: header, remember: remember) {
            return existing
        }
        let wire = try ContentCipher.seal(data, header: header, using: session)
        let privatePart = header.binding.audience == .personal &&
            (header.binding.kind == "piccante_seed" || header.binding.kind == "draw_guess_history")
        let epoch = privatePart ? session.identity.epochID : nil
        let entry = Entry(
            commitment: Self.commitment(for: wire, data: data, key: key, epoch: epoch), wire: wire,
            sourceEpoch: epoch, operation: ContentRetryBatch.current?.operation
        )
        try write(entry, to: url, remember: remember)
        return wire
    }

    private func write(_ entry: Entry, to url: URL, remember: (URL, Data) -> Void) throws {
        let bytes = try JSONEncoder().encode(entry)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        remember(url, entry.commitment)
    }

    private func read(
        _ url: URL, data: Data, session: EncryptionSession, header: SealedContentHeader, remember: (URL, Data) -> Void
    ) throws -> String? {
        let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url))
        let cached = try ContentCipher(entry.wire)
        let old = cached.header
        if Self.latestOnly(header.binding.kind), old.binding.revision != header.binding.revision {
            return nil
        }
        guard old.author == header.author, old.couple == header.couple, old.binding == header.binding else {
            throw ContentProtectionError.revoked
        }
        guard let archive = session.archives[old.archive] else { try stopRetry(in: session) }
        let key = Self.retryKey(archive, header: old)
        let expected = Self.commitment(for: entry.wire, data: data, key: key, epoch: entry.sourceEpoch)
        guard entry.commitment == expected else { throw ContentProtectionError.conflictingRevision }
        if let origin = entry.sourceEpoch, session.epochs[origin] == nil { try stopRetry(in: session) }
        remember(url, entry.commitment)
        let isSeed = header.binding.kind == "piccante_seed" && entry.sourceEpoch != nil
        if old == header || isSeed, entry.sourceEpoch == nil || entry.sourceEpoch == session.identity.epochID {
            return entry.wire
        }

        try requireRotation(from: old.epoch ?? entry.sourceEpoch, session: session)
        // Only this local seed must stay byte-identical so the reissued
        // commitments still describe the original hide. It never leaves here.
        if isSeed, let current = session.identity.epochID {
            let mac = Self.commitment(for: entry.wire, data: data, key: key, epoch: current)
            let updated = Entry(commitment: mac, wire: entry.wire, sourceEpoch: current, operation: entry.operation)
            try write(updated, to: url, remember: remember)
            return entry.wire
        }
        return nil
    }

    private func requireRotation(from epoch: UUID?, session: EncryptionSession) throws {
        // Never retarget an old draft during login, partner recovery or a
        // standalone edit. A tracked retry first checks the original receipt
        // and that the couple never separated across the two key periods.
        guard PaeoniaEncryption.pendingIdentity == session.identity else { throw ContentProtectionError.revoked }
        guard let epoch, epoch != session.identity.epochID, session.epochs[epoch] != nil else {
            throw DeliveryUnconfirmed()
        }
        guard let confirmed = PaeoniaEncryption.retryEpoch else { throw RotationRequired(previousEpoch: epoch) }
        guard confirmed == epoch else { throw ContentProtectionError.revoked }
    }

    private func stopRetry(in session: EncryptionSession) throws -> Never {
        if PaeoniaEncryption.pendingIdentity == session.identity { throw DeliveryUnconfirmed() }
        throw ContentProtectionError.revoked
    }

    private static func retryKey(_ key: SymmetricKey, header: SealedContentHeader) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data(("paeonia.retry.1." + header.encoded).utf8), outputByteCount: 32
        )
    }

    private static func commitment(for wire: String, data: Data, key: SymmetricKey, epoch: UUID?) -> Data {
        var mac = HMAC<SHA256>(key: key)
        if let epoch { mac.update(data: Data(("private-part." + epoch.encryptionID + ".").utf8)) }
        mac.update(data: Data(wire.utf8))
        mac.update(data: data)
        return Data(mac.finalize())
    }

    /// A late completion may name the same path as a later location,
    /// new upload or re-seal. It may remove only the exact entry it used.
    package func remove(_ url: URL, matching commitment: Data) throws {
        let saved = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url))
        if saved.commitment == commitment { try FileManager.default.removeItem(at: url) }
    }

    /// Called only for drafts nobody sends any more. A different account, a newer
    /// location, and other queued writes must survive. An upload is sealed under an
    /// operation of its own inside its write's, so `kept` names those another write took over.
    func removeStopped(_ operations: Set<UUID>, keeping kept: Set<UUID>, author: UUID) throws {
        let folder = directory.appending(path: author.encryptionID, directoryHint: .isDirectory)
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return }
        for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard let saved = try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: url)) else { continue }
            let revision = (try? ContentCipher(saved.wire))?.header.binding.revision ?? ""
            func isSealed(for ids: Set<UUID>) -> Bool { ids.contains { revision.hasPrefix($0.encryptionID) } }
            let isStopped = saved.operation.map(operations.contains) == true || isSealed(for: operations)
            if isStopped, !isSealed(for: kept) { try files.removeItem(at: url) }
        }
    }

    private static func latestOnly(_ kind: String) -> Bool {
        kind == "location_fix" || kind == "member_talk"
    }

    package func forgetLatest(_ kind: String, object: String, author: UUID) throws {
        guard Self.latestOnly(kind) else { throw ContentProtectionError.wrongContext }
        let url = try location(author: author, binding: ContentBinding(kind, object: object, revision: "latest"))
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// A binding names its retry entry, or the operation does when several operations share one binding.
    private func location(
        author: UUID, binding: ContentBinding, grant: String? = nil, operation: UUID? = nil
    ) throws -> URL {
        var folder = directory.appending(path: author.encryptionID, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let owner = operation.map { "op:" + $0.encryptionID } ?? binding.revision
        let revision = Self.latestOnly(binding.kind) ? "latest" : owner
        let name = grant.map { "grant:" + $0 } ?? [binding.kind, binding.object, revision].joined(separator: ".")
        let hash = Data(SHA256.hash(data: Data(name.utf8))).base64EncodedString()
        return folder.appending(path: hash.replacingOccurrences(of: "/", with: "_"))
    }

    package func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}
