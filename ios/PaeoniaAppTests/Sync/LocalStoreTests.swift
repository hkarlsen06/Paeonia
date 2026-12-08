import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct LocalStoreTests {
    @Test func opensAStoreWhoseDirectoryDoesNotExistYet() throws {
        let rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalStoreTests-\(UUID().uuidString)", isDirectory: true)
        let storeURL = rootDirectory
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("default.store")
        defer { try? FileManager.default.removeItem(at: rootDirectory) }

        _ = try PaeoniaLocalStore(url: storeURL)

        #expect(FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test func replacesAStoreFileThatIsNotADatabase() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("default.store")
        let garbage = Data("not a database, \(UUID().uuidString)".utf8)
        let leftovers = [storeURL, directory.appendingPathComponent("default.store-wal")]
        for file in leftovers {
            try garbage.write(to: file)
        }
        #expect(throws: (any Error).self) { try PaeoniaLocalStore(url: storeURL) }

        let store = try PaeoniaLocalStore.openReplacingAnUnopenableStore(at: storeURL)

        #expect(try ModelContext(store.container).fetchCount(FetchDescriptor<LocalPendingSyncOperation>()) == 0)
        for file in leftovers {
            let remaining = (try? Data(contentsOf: file)) ?? Data()
            #expect(!remaining.contains(garbage), "\(file.lastPathComponent) still holds the old bytes")
        }
    }

    @Test func reportsTheCodesOfTheErrorUnderSwiftData() throws {
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalStoreTests-\(UUID().uuidString).store")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        try Data("not a database, \(UUID().uuidString)".utf8).write(to: storeURL)

        let error = try #require(throws: (any Error).self) { try PaeoniaLocalStore(url: storeURL) }

        let codes = LocalStoreOpenFailure(error).codes
        #expect(codes.contains("NSCocoaErrorDomain 259"), "\(codes) from \(error)")
        #expect(codes.contains("NSSQLiteErrorDomain 26"), "\(codes) from \(error)")
    }
}
