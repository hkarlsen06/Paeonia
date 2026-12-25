import Foundation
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
        let alias = fixture.root.appending(path: "Alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: fixture.group)
        let throughAlias = alias.appending(path: "Library/Application Support/default.store")
        let linked = LocalStoreFiles(current: throughAlias, group: fixture.group, support: fixture.support)
        #expect(linked.database == destination)
        let neighbor = fixture.root.appending(path: "Group Backup/default.store")
        let separate = LocalStoreFiles(current: neighbor, group: fixture.group, support: fixture.support)
        #expect(separate.database == neighbor)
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

    @Test func groupedStoreStaysPrivateAndOutOfBackups() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let owner = UUID()
        let files = fixture.files
        #expect(files.database.path.hasPrefix(fixture.support.path + "/"))
        try autoreleasepool {
            let context = ModelContext(try PaeoniaLocalStore(files: files).container)
            context.insert(LocalAccessSyncSnapshot(ownerUserID: owner, relationshipStateData: Data([1])))
            try context.save()
        }
        try autoreleasepool {
            let context = ModelContext(try PaeoniaLocalStore(files: files).container)
            #expect(try context.fetch(FetchDescriptor<LocalAccessSyncSnapshot>()).map(\.ownerUserID) == [owner])
        }
        for url in [files.database.deletingLastPathComponent(), files.database] {
            #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.original.path))
    }

    @Test func purgeRemovesQuarantinedStoresAndKeepsTheDatabase() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let folder = fixture.files.database.deletingLastPathComponent()
        let quarantines = [fixture.support, folder].map { $0.appending(path: LocalStoreFiles.quarantine) }
        for url in quarantines {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data([1]).write(to: url.appending(path: "copy"))
        }
        try Data([2]).write(to: fixture.files.database)
        try AppStoragePrivacy.purgeStoreRecovery(in: fixture.support)
        for url in quarantines { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        #expect(try Data(contentsOf: fixture.files.database) == Data([2]))
    }

    @Test func missingDatabaseWithOrphanLogCannotBecomeAnEmptyStore() throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        let db = fixture.support.appending(path: "already-private.store")
        let files = LocalStoreFiles(current: db, group: fixture.group, support: fixture.support)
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
