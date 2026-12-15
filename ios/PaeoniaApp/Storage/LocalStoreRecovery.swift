import CoreData
import Darwin
import Foundation
import SwiftData

/// The shared copy may predate sign-out, pairing changes, deletions, or successful
/// retries. Preserve its bytes privately. Never connect it to the sync repositories.
nonisolated struct LocalStoreRecovery: Sendable {
    private let source: URL
    let directory: URL
    private var files: FileManager { .default }
    private static let checked = "checked-"

    init?(_ layout: LocalStoreFiles) {
        guard let legacy = layout.legacy else { return nil }
        source = legacy
        directory = layout.database.deletingLastPathComponent()
            .appending(path: LocalStoreFiles.quarantine).appending(path: "secondary")
    }

    var hasUnresolvedRecovery: Bool {
        do {
            if try !LocalStoreFiles.existing(at: source).isEmpty { return true }
            return try files.contentsOfDirectory(atPath: directory.path).contains { !$0.hasPrefix(Self.checked) }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return false
        } catch {
            return true
        }
    }

    /// Called after the current store opens and retried before account cleanup.
    /// Only the app uses these databases. Neither the shared files nor the
    /// completed backup are ever opened by SQLite during this process.
    func archive() throws {
        let originals = try LocalStoreFiles.existing(at: source)
        guard !originals.isEmpty else { return }
        try Self.protectDirectory(directory.deletingLastPathComponent())
        try Self.protectDirectory(directory)
        let staging = directory.appending(path: ".staging")
        let working = directory.appending(path: ".inspection")
        // Both scratch areas precede publication. A crash here leaves the
        // authoritative source intact, even when the scratch copy is incomplete.
        for scratch in [staging, working] where files.fileExists(atPath: scratch.path) {
            try files.removeItem(at: scratch)
        }
        let saved = try existingCopy(of: originals) ?? publish(originals, staging: staging, working: working)
        try Self.synchronize(directory)
        try Self.synchronize(directory.deletingLastPathComponent())
        try Self.synchronize(directory.deletingLastPathComponent().deletingLastPathComponent())
        guard try LocalStoreFiles.existing(at: source) == originals,
              try Self.matches(originals, in: saved) else { throw CocoaError(.fileReadCorruptFile) }
        for item in originals.reversed() {
            // Delete the database last. Never strand a newly appeared sidecar.
            if item == source, try LocalStoreFiles.existing(at: source) != [source] {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Self.retire(item, verifiedBy: saved.appending(path: item.lastPathComponent))
        }
        guard try LocalStoreFiles.existing(at: source).isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private func existingCopy(of originals: [URL]) throws -> URL? {
        let saved = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try saved.first { try Self.matches(originals, in: $0) }
    }

    private func publish(_ originals: [URL], staging: URL, working: URL) throws -> URL {
        try Self.protectDirectory(staging)
        defer { try? files.removeItem(at: staging) }
        for url in originals { try Self.copy(url, into: staging) }
        try Self.synchronize(staging)
        guard try Self.matches(originals, in: staging) else { throw CocoaError(.fileReadCorruptFile) }

        // Inspection can checkpoint a WAL. Only a throwaway copy may be opened.
        // An incompatible schema, unknown status, or unreadable outbox must warn.
        let checked = (try? inspect(staging, working: working)) == true
        if files.fileExists(atPath: working.path) { try files.removeItem(at: working) }
        let name = (checked ? Self.checked : "") + UUID().uuidString
        let saved = directory.appending(path: name)
        try files.moveItem(at: staging, to: saved)
        return saved
    }

    private func inspect(_ staging: URL, working: URL) throws -> Bool {
        // A status count needs only SQLite's files. Avoid duplicating the
        // external request bodies in the disposable inspection area.
        try Self.protectDirectory(working)
        let items = try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        for item in items where try Self.kind(item) == .typeRegular {
            try files.copyItem(at: item, to: working.appending(path: item.lastPathComponent))
        }
        let url = working.appending(path: source.lastPathComponent)
        guard files.fileExists(atPath: url.path),
              let model = NSManagedObjectModel.makeManagedObjectModel(for: PaeoniaLocalStore.models) else {
            return false
        }
        let options = [NSReadOnlyPersistentStoreOption: true]
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: options
        )
        guard model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else { return false }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(type: .sqlite, at: url, options: options)
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "LocalPendingSyncOperation")
            request.predicate = NSPredicate(
                format: "statusRawValue == nil OR statusRawValue != %@", SyncPendingOperationStatus.succeeded.rawValue
            )
            request.fetchLimit = 1
            return try context.count(for: request) == 0
        }
    }

    private static func protectDirectory(_ url: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: url, withIntermediateDirectories: false,
                                      attributes: AppStoragePrivacy.completeAttributes)
        }
        guard try kind(url) == .typeDirectory else { throw CocoaError(.fileReadCorruptFile) }
        try files.setAttributes(AppStoragePrivacy.completeAttributes, ofItemAtPath: url.path)
        try AppStoragePrivacy.excludeFromBackup(url)
    }

    private static func kind(_ url: URL) throws -> FileAttributeType {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let type = attributes[.type] as? FileAttributeType, type == .typeDirectory || type == .typeRegular else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return type
    }

    private static func copy(_ url: URL, into directory: URL) throws {
        let target = directory.appending(path: url.lastPathComponent)
        if try kind(url) == .typeDirectory {
            try protectDirectory(target)
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try copy(child, into: target)
            }
            try synchronize(target)
            return
        }
        let input = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard input >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(input) }
        try Data().write(to: target, options: [.withoutOverwriting, .completeFileProtection])
        try AppStoragePrivacy.excludeFromBackup(target)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        guard fcopyfile(input, output.fileDescriptor, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        try output.synchronize()
    }

    private static func synchronize(_ directory: URL) throws {
        let handle = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard handle >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(handle) }
        guard fsync(handle) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Walk the verified names only. A changed file or a newly arrived blob
    /// cannot be swept away by a recursive directory removal.
    private static func retire(_ url: URL, verifiedBy saved: URL) throws {
        let files = FileManager.default
        let type = try kind(url)
        guard try kind(saved) == type else { throw CocoaError(.fileReadCorruptFile) }
        if type == .typeDirectory {
            for name in try files.contentsOfDirectory(atPath: saved.path) {
                try retire(url.appending(path: name), verifiedBy: saved.appending(path: name))
            }
            guard rmdir(url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else {
            guard files.contentsEqual(atPath: url.path, andPath: saved.path) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard unlink(url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func matches(_ originals: [URL], in directory: URL) throws -> Bool {
        let files = FileManager.default
        let names = Set(originals.map(\.lastPathComponent))
        guard try kind(directory) == .typeDirectory,
              try Set(files.contentsOfDirectory(atPath: directory.path)) == names else {
            return false
        }
        for url in originals {
            let target = directory.appending(path: url.lastPathComponent)
            let type = try kind(url)
            guard try kind(target) == type else { return false }
            if type == .typeDirectory {
                let children = try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                guard try matches(children, in: target) else { return false }
            } else if !files.contentsEqual(atPath: url.path, andPath: target.path) {
                return false
            }
        }
        return true
    }
}
