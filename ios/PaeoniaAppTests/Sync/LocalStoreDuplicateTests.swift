import Foundation
import SQLite3
import SwiftData
import Testing
@testable import PaeoniaApp

@MainActor
struct LocalStoreDuplicateTests {
    @Test func anUnrecognizedSecondaryDoesNotBlockTheCurrentPrivateStore() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        try createSecondaryWithLog(fixture, sql: """
        CREATE TABLE drafts(value TEXT);
        INSERT INTO drafts VALUES ('unrecognized-synthetic-draft');
        """)
        let parent = fixture.original.deletingLastPathComponent()
        let blobs = parent.appending(path: ".default_SUPPORT/_EXTERNAL_DATA")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try Data("private blob".utf8).write(to: blobs.appending(path: ".opaque"))
        try Data("unreadable sidecar".utf8).write(to: parent.appending(path: "default.store-journal"))
        let originals = try snapshotFiles(in: parent)
        let unrelated = parent.appending(path: "unrelated")
        try Data([7]).write(to: unrelated)
        let current = try assertPrivateOnly(fixture, owner: owner)
        let saved = try savedStore(fixture)
        #expect(try snapshotFiles(in: saved, verifyProtection: true) == originals)
        #expect(try snapshotFiles(in: parent) == ["unrelated": Data([7])])
        try current.retrySecondaryRecoveryBeforePurge()
        try AppStoragePrivacy.purgeStoreRecovery(in: fixture.support)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(!current.hasUnresolvedRecovery)
        try assertPrivateOnly(fixture, owner: owner, warning: false)
    }

    @Test func aQueueOnlyInTheOldLogCannotResurrectDeletedOrSignedOutData() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        let payload = Data(repeating: 0x63, count: 2_250_000)
        try seedSecondary(fixture, owners: [owner, UUID()], status: .succeeded, payload: payload)
        try createSecondaryWithLog(fixture, sql: """
        UPDATE ZLOCALPENDINGSYNCOPERATION SET ZSTATUSRAWVALUE = 'queued';
        """)
        let original = try snapshotFiles(in: fixture.original.deletingLastPathComponent())
        try assertPrivateOnly(fixture, owner: owner)
        let saved = try savedStore(fixture)
        #expect(try snapshotFiles(in: saved, verifyProtection: true) == original)
        #expect(try snapshotFiles(in: fixture.original.deletingLastPathComponent()).isEmpty)
        // Reopen a second disposable copy, never the files held for recovery.
        let verification = fixture.root.appending(path: "verification")
        try FileManager.default.copyItem(at: saved, to: verification)
        let url = verification.appending(path: "default.store")
        let store = try PaeoniaLocalStore(url: url)
        let context = ModelContext(store.container)
        let queued = try context.fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(queued.count == 2)
        #expect(queued.allSatisfy { $0.status == .queued && $0.requestData == payload })
        try assertPrivateOnly(fixture, owner: owner)
        #expect(try savedStore(fixture) == saved)
    }

    @Test func theSameDatabaseWithANewLogAndAnUnknownStatusRequiresSeparateRecovery() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        try seedSecondary(fixture, owners: [owner], status: .succeeded)
        let source = try Data(contentsOf: fixture.original)
        try assertPrivateOnly(fixture, owner: owner, warning: false)
        let first = try savedStore(fixture)
        try source.write(to: fixture.original)
        try createSecondaryWithLog(fixture, sql: """
        UPDATE ZLOCALPENDINGSYNCOPERATION SET ZSTATUSRAWVALUE = 'future_pending';
        """)
        let updated = try snapshotFiles(in: fixture.original.deletingLastPathComponent())
        try assertPrivateOnly(fixture, owner: owner)
        let directory = first.deletingLastPathComponent()
        let copies = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        try #require(copies.count == 2)
        let second = try #require(copies.first { $0 != first })
        #expect(try Data(contentsOf: first.appending(path: "default.store")) == source)
        #expect(try snapshotFiles(in: second, verifyProtection: true) == updated)
    }

    @Test(arguments: SyncPendingOperationStatus.allCases)
    func everyNonSuccessRemainsIsolatedAndWarns(status: SyncPendingOperationStatus) throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        try seedSecondary(fixture, owners: [UUID()], status: status)
        let previous = try Data(contentsOf: fixture.original)
        for _ in 0..<2 {
            try assertPrivateOnly(fixture, owner: owner, warning: status != .succeeded)
            #expect(!FileManager.default.fileExists(atPath: fixture.original.path))
            let file = try savedStore(fixture).appending(path: fixture.original.lastPathComponent)
            #expect(try Data(contentsOf: file) == previous)
        }
    }

    @Test func repeatedEmptySecondaryAndAnInterruptedCopyStayIdempotent() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        try seedSecondary(fixture, owners: [], status: .queued)
        let source = try Data(contentsOf: fixture.original)
        let directory = try #require(LocalStoreRecovery(fixture.files)?.directory)
        for name in [".staging", ".inspection"] {
            let scratch = directory.appending(path: name)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            try Data([0]).write(to: scratch.appending(path: "partial"))
        }
        try assertPrivateOnly(fixture, owner: owner, warning: false)
        let saved = try savedStore(fixture)
        let parent = fixture.original.deletingLastPathComponent()
        for item in try FileManager.default.contentsOfDirectory(at: saved, includingPropertiesForKeys: nil) {
            try FileManager.default.copyItem(at: item, to: parent.appending(path: item.lastPathComponent))
        }
        try assertPrivateOnly(fixture, owner: owner, warning: false)
        #expect(try savedStore(fixture) == saved)
        #expect(!FileManager.default.fileExists(atPath: fixture.original.path))
        #expect(try Data(contentsOf: saved.appending(path: "default.store")) == source)
    }

    @Test(arguments: [false, true])
    func orphanedOrUnreadableSecondaryFilesStayRecoverable(onlyLog: Bool) throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        let parent = fixture.original.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let file = onlyLog ? URL(fileURLWithPath: fixture.original.path + "-wal") : fixture.original
        let marker = Data("uncertain-legacy-queue".utf8)
        try marker.write(to: file)
        try assertPrivateOnly(fixture, owner: owner)
        let archived = try savedStore(fixture).appending(path: file.lastPathComponent)
        #expect(try Data(contentsOf: archived) == marker)
        #expect(try snapshotFiles(in: parent).isEmpty)
    }

    @Test(arguments: [false, true])
    func aBlockedSecondaryRetriesWithoutTouchingAnUnrelatedFile(inBlobDirectory: Bool) throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = try seedPrivate(fixture)
        try seedSecondary(fixture, owners: [owner], status: .queued)
        let original = try Data(contentsOf: fixture.original)
        let unrelated = fixture.root.appending(path: "untouched")
        try Data([9]).write(to: unrelated)
        let blobs = fixture.original.deletingLastPathComponent().appending(path: ".default_SUPPORT/_EXTERNAL_DATA")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let wal = URL(fileURLWithPath: fixture.original.path + "-wal")
        let link = inBlobDirectory ? blobs.appending(path: "link") : wal
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)
        #expect(fixture.files.isReadable)
        let store = try assertPrivateOnly(fixture, owner: owner)
        #expect(throws: (any Error).self) { try store.retrySecondaryRecoveryBeforePurge() }
        #expect(try Data(contentsOf: fixture.original) == original)
        try FileManager.default.removeItem(at: link)
        try store.retrySecondaryRecoveryBeforePurge()
        #expect(!FileManager.default.fileExists(atPath: fixture.original.path))
        #expect(try Data(contentsOf: savedStore(fixture).appending(path: "default.store")) == original)
        try AppStoragePrivacy.purgeStoreRecovery(in: fixture.support)
        #expect(!store.hasUnresolvedRecovery)
        #expect(try Data(contentsOf: unrelated) == Data([9]))
    }

    @Test func anInvalidPrivateFileCannotPromoteTheOlderStore() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        try seedSecondary(fixture, owners: [UUID()], status: .queued)
        let old = try Data(contentsOf: fixture.original)
        let db = fixture.files.database
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("synthetic-damaged-private-file".utf8)
        try bytes.write(to: db)
        #expect(throws: (any Error).self) { try PaeoniaLocalStore(files: fixture.files) }
        #expect(try !fixture.files.quarantineUnrecognizedStore())
        #expect(try Data(contentsOf: db) == bytes)
        #expect(try Data(contentsOf: fixture.original) == old)
    }
}

private extension LocalStoreDuplicateTests {
    typealias Fixture = LocalStorePrivacyTests.Fixture

    func savedStore(_ fixture: Fixture) throws -> URL {
        let directory = try #require(LocalStoreRecovery(fixture.files)?.directory)
        let saves = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        try #require(saves.count == 1)
        return try #require(saves.first)
    }

    func snapshotFiles(in directory: URL, verifyProtection: Bool = false) throws -> [String: Data] {
        let files = FileManager.default
        let paths = try files.subpathsOfDirectory(atPath: directory.path)
        var snapshot = [String: Data]()
        for path in [""] + paths {
            let url = path.isEmpty ? directory : directory.appending(path: path)
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey, .isRegularFileKey])
            if verifyProtection {
                #expect(values.isExcludedFromBackup == true)
                #if os(iOS) && !targetEnvironment(simulator)
                #expect(try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection == .complete)
                #endif
            }
            if values.isRegularFile == true { snapshot[path] = try Data(contentsOf: url) }
        }
        return snapshot
    }

    func seedPrivate(_ fixture: Fixture) throws -> UUID {
        let owner = UUID()
        let store = try PaeoniaLocalStore(url: fixture.files.database)
        let context = ModelContext(store.container)
        context.insert(LocalAccessSyncSnapshot(ownerUserID: owner, relationshipStateData: Data("current".utf8)))
        try context.save()
        return owner
    }

    func seedSecondary(
        _ fixture: Fixture, owners: [UUID], status: SyncPendingOperationStatus,
        payload: Data = Data("synthetic-queued-draft".utf8)
    ) throws {
        let seed = fixture.root.appending(path: "secondary.store")
        let old = try PaeoniaLocalStore(url: seed)
        let context = ModelContext(old.container)
        for owner in owners {
            context.insert(LocalAccessSyncSnapshot(ownerUserID: owner, relationshipStateData: Data("deleted".utf8)))
            context.insert(LocalPendingSyncOperation(
                ownerUserID: owner,
                operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
                operationKind: .submitDailyAnswer,
                idempotencyScope: "synthetic",
                requestData: payload,
                status: status
            ))
        }
        try context.save()
        try fixture.snapshot(from: seed)
        let support = fixture.root.appending(path: ".secondary_SUPPORT")
        if FileManager.default.fileExists(atPath: support.path) {
            let group = fixture.original.deletingLastPathComponent()
            try FileManager.default.copyItem(at: support, to: group.appending(path: ".default_SUPPORT"))
        }
    }

    /// Only a copied, closed source reaches the migration. Hold the writer open on
    /// the fixture's seed while copying so the commit stays exclusively in its WAL.
    func createSecondaryWithLog(_ fixture: Fixture, sql: String) throws {
        let seed = fixture.root.appending(path: "log-seed.store")
        let files = FileManager.default
        if files.fileExists(atPath: fixture.original.path) {
            try files.moveItem(at: fixture.original, to: seed)
        } else {
            let parent = fixture.original.deletingLastPathComponent()
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var writer: OpaquePointer?
        try #require(sqlite3_open(seed.path, &writer) == SQLITE_OK)
        defer { sqlite3_close(writer) }
        let statement = "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; " + sql
        try #require(sqlite3_exec(writer, statement, nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_changes(writer) > 0)
        for suffix in ["", "-wal", "-shm"] {
            try files.copyItem(atPath: seed.path + suffix, toPath: fixture.original.path + suffix)
        }
    }

    @discardableResult
    func assertPrivateOnly(_ fixture: Fixture, owner: UUID, warning: Bool = true) throws -> PaeoniaLocalStore {
        let current = try PaeoniaLocalStore(files: fixture.files)
        #expect(current.hasUnresolvedRecovery == warning)
        let context = ModelContext(current.container)
        let rows = try context.fetch(FetchDescriptor<LocalAccessSyncSnapshot>())
        #expect(rows.map(\.ownerUserID) == [owner])
        #expect(rows.first?.relationshipStateData == Data("current".utf8))
        #expect(try context.fetchCount(FetchDescriptor<LocalPendingSyncOperation>()) == 0)
        return current
    }
}
