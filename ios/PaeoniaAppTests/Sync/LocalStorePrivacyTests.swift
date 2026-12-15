import Foundation
import SQLite3
import SwiftData
import Testing
@testable import PaeoniaApp

@MainActor
struct LocalStorePrivacyTests {
    struct Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var group: URL { root.appending(path: "Group") }
        var support: URL { root.appending(path: "Application Support") }
        var original: URL { group.appending(path: "Library/Application Support/default.store") }
        var files: LocalStoreFiles { .init(current: original, group: group, support: support) }

        func clean() {
            try? FileManager.default.removeItem(at: root)
        }

        /// Releasing a SwiftData container can leave its coordinator writing to the
        /// WAL. An upgrade starts with the previous process gone. A standalone
        /// SQLite backup gives the migrator that same closed, committed store.
        func snapshot(from url: URL) throws {
            try FileManager.default.createDirectory(
                at: original.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            var reader: OpaquePointer?
            var writer: OpaquePointer?
            defer {
                sqlite3_close(reader)
                sqlite3_close(writer)
            }
            try #require(sqlite3_open_v2(url.path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
            try #require(sqlite3_open(original.path, &writer) == SQLITE_OK)
            let backup = try #require(sqlite3_backup_init(writer, "main", reader, "main"))
            let result = sqlite3_backup_step(backup, -1)
            let finished = sqlite3_backup_finish(backup)
            try #require(result == SQLITE_DONE)
            try #require(finished == SQLITE_OK)
        }
    }

    @Test func storageChoiceDoesNotChangeWhenTheLastSharedFileMoves() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let destination = fixture.files.database
        let files = FileManager.default
        try files.createDirectory(at: fixture.original.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(fixture.files.database == destination)
        try Data([1]).write(to: fixture.original)
        #expect(fixture.files.database == destination)
        try files.removeItem(at: fixture.original)
        #expect(fixture.files.database == destination)
        #expect(fixture.files.legacy == fixture.original)
        let alias = fixture.root.appending(path: "Alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: fixture.group)
        let throughAlias = alias.appending(path: "Library/Application Support/default.store")
        let linked = LocalStoreFiles(current: throughAlias, group: fixture.group, support: fixture.support)
        #expect(linked.database == destination)
        let neighbor = fixture.root.appending(path: "Group Backup/default.store")
        let separate = LocalStoreFiles(current: neighbor, group: fixture.group, support: fixture.support)
        #expect(separate.legacy == nil)
    }

    @Test func productionConfigurationKeepsDatabaseOutsideEverySharedContainer() {
        #expect(PaeoniaApp.isHostingUnitTests)
        #expect(!PaeoniaApp.opensProductionRoot)
        let schema = Schema(PaeoniaLocalStore.models)
        let current = ModelConfiguration(schema: schema).url
        let support = URL.applicationSupportDirectory
        let files = LocalStoreFiles(current: current, group: PaeoniaAppGroup.containerURL, support: support)
        let root = support.standardizedFileURL.pathComponents
        #expect(files.database.standardizedFileURL.pathComponents.starts(with: root))
        if let group = PaeoniaAppGroup.containerURL {
            let shared = files.database.resolvingSymlinksInPath().pathComponents
                .starts(with: group.resolvingSymlinksInPath().pathComponents)
            #expect(!shared)
        }
    }

    @Test func groupedStoreRetainsLocalValuesAndReopensPrivately() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = UUID()
        let marker = Data("private-local-store-\(owner)".utf8)
        try autoreleasepool {
            let seed = fixture.root.appending(path: "seed.store")
            let old = try PaeoniaLocalStore(url: seed)
            let context = ModelContext(old.container)
            context.insert(LocalAccessSyncSnapshot(ownerUserID: owner, relationshipStateData: marker))
            try context.save()
            try fixture.snapshot(from: seed)
        }
        let files = fixture.files
        #expect(files.database.path.hasPrefix(fixture.support.path + "/"))
        for _ in 0..<2 {
            try autoreleasepool {
                let store = try PaeoniaLocalStore(files: files)
                let context = ModelContext(store.container)
                let row = try #require(context.fetch(FetchDescriptor<LocalAccessSyncSnapshot>()).first)
                #expect(row.ownerUserID == owner)
                #expect(row.relationshipStateData == marker)
                let values = try files.database.resourceValues(forKeys: [.isExcludedFromBackupKey])
                #expect(values.isExcludedFromBackup == true)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.original.path))
    }

    @Test func originalAndSidecarsSurviveAnInterruptedOrUnopenableUpgrade() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let folder = fixture.original.deletingLastPathComponent()
        let support = folder.appending(path: ".default_SUPPORT/_EXTERNAL_DATA")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let wal = URL(fileURLWithPath: fixture.original.path + "-wal")
        let blob = support.appending(path: "synthetic-blob")
        let marker = Data("synthetic-private-draft".utf8)
        for url in [fixture.original, wal, blob] { try marker.write(to: url) }
        let files = fixture.files
        try files.prepare()
        let location = files.database.deletingLastPathComponent()
        #expect(try Data(contentsOf: URL(fileURLWithPath: files.database.path + "-wal")) == marker)
        let copy = location.appending(path: ".default_SUPPORT/_EXTERNAL_DATA/synthetic-blob")
        #expect(try Data(contentsOf: copy) == marker)
        #expect(throws: (any Error).self) { try PaeoniaLocalStore(files: files) }
        #expect(try !files.quarantineUnrecognizedStore())
        for url in [fixture.original, wal, blob] { #expect(try Data(contentsOf: url) == marker) }
    }

    @Test func aCommittedWriteThatOnlyExistsInTheLogSurvivesTheCopy() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        try FileManager.default.createDirectory(
            at: fixture.original.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        var old: OpaquePointer?
        try #require(sqlite3_open(fixture.original.path, &old) == SQLITE_OK)
        defer { sqlite3_close(old) }
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE drafts(value TEXT);
        INSERT INTO drafts(value) VALUES ('synthetic-unsent-private-draft');
        """
        try #require(sqlite3_exec(old, sql, nil, nil, nil) == SQLITE_OK)
        let marker = Data("synthetic-unsent-private-draft".utf8)
        let wal = URL(fileURLWithPath: fixture.original.path + "-wal")
        try #require(try !Data(contentsOf: fixture.original).contains(marker))
        try #require(try Data(contentsOf: wal).contains(marker))
        let files = fixture.files
        try files.prepare()
        var reopened: OpaquePointer?
        try #require(sqlite3_open(files.database.path, &reopened) == SQLITE_OK)
        defer { sqlite3_close(reopened) }
        var read: OpaquePointer?
        try #require(sqlite3_prepare_v2(reopened, "SELECT value FROM drafts", -1, &read, nil) == SQLITE_OK)
        defer { sqlite3_finalize(read) }
        try #require(sqlite3_step(read) == SQLITE_ROW)
        let text = try #require(sqlite3_column_text(read, 0))
        #expect(String(cString: text) == "synthetic-unsent-private-draft")
    }

    @Test(arguments: [false, true])
    func aChangedSourceCannotBeDeletedAfterAnInterruptedMigration(onlyLogChanged: Bool) throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let root = fixture.original.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1]).write(to: fixture.original)
        let changed = onlyLogChanged ? URL(fileURLWithPath: fixture.original.path + "-wal") : fixture.original
        if onlyLogChanged { try Data([3]).write(to: changed) }
        try fixture.files.prepare()
        try Data([2]).write(to: changed)
        #expect(throws: (any Error).self) { try fixture.files.finish() }
        #expect(try Data(contentsOf: changed) == Data([2]))
        if onlyLogChanged { #expect(try Data(contentsOf: fixture.original) == Data([1])) }
    }

    @Test func missingDatabaseWithOrphanLogCannotBecomeAnEmptyStore() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        let db = fixture.support.appending(path: "already-private.store")
        let files = LocalStoreFiles(current: db, group: fixture.group, support: fixture.support)
        #expect(files.legacy == nil)
        #expect(files.database == db)
        let wal = URL(fileURLWithPath: db.path + "-wal")
        let marker = Data("queued-write".utf8)
        try marker.write(to: wal)
        #expect(throws: (any Error).self) { try PaeoniaLocalStore.openReplacingAnUnopenableStore(at: db) }
        #expect(!FileManager.default.fileExists(atPath: db.path))
        #expect(try Data(contentsOf: wal) == marker)
    }

    @Test func validSQLiteSignatureAndUnreadableSidecarFailClosed() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        let db = fixture.support.appending(path: "private.store")
        try Data("SQLite format 3\0".utf8).write(to: db)
        let files = LocalStoreFiles(database: db)
        #expect(try !files.quarantineUnrecognizedStore())
        let wal = URL(fileURLWithPath: db.path + "-wal")
        try FileManager.default.createSymbolicLink(at: wal, withDestinationURL: db)
        #expect(!files.isReadable)
        #expect(throws: (any Error).self) { try files.prepare() }
        #expect(FileManager.default.fileExists(atPath: db.path))
    }
}
