import CoreData
import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

@MainActor
struct LocalStoreUpgradeTests {
    /// "Entity.attr", or a bare "Entity", for data that people's copies may lose on purpose.
    static let droppedProperties: Set<String> = []

    @Test func everyRecordedSchemaUpgradesWithoutLosingAValue() throws {
        let fixtures = try SchemaFixture.recorded()
        #expect(!fixtures.isEmpty, "No recorded schemas in \(SchemaFixture.directory.path)")
        let current = try SchemaFixture.currentModel()

        for fixture in fixtures {
            let storeURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalStoreUpgradeTests-\(UUID().uuidString).store")
            defer { Self.removeStoreFiles(at: storeURL) }

            let sentinels = SchemaFixture.sentinels(for: fixture.model)
            guard sentinels.problems.isEmpty else {
                Issue.record("Schema \(fixture.name): \(sentinels.problems.joined(separator: " "))")
                continue
            }
            try Self.seed(fixture.model, with: sentinels.values, at: storeURL)

            do {
                _ = try PaeoniaLocalStore(url: storeURL)
            } catch {
                Issue.record("""
                Schema \(fixture.name) no longer opens: \(error). \
                A required property without a default, a changed type, or a rename without \
                @Attribute(originalName:) stops the store opening. The app then deletes it and \
                starts an empty one, so people lose what is on their phone and has not synced yet, \
                and the app syncs everything again.
                """)
                continue
            }

            for problem in try Self.lostValues(
                expected: sentinels.values, in: current, at: storeURL, schema: fixture.name
            ) {
                Issue.record(Comment(rawValue: problem))
            }
        }
    }

    @Test func theCurrentSchemaIsRecorded() throws {
        let current = try SchemaFixture.currentModel()
        let hashes = current.entityVersionHashesByName
        guard try !SchemaFixture.recorded().contains(where: { $0.model.entityVersionHashesByName == hashes }) else {
            return
        }
        let file = try SchemaFixture.record(current)
        Issue.record("""
        Recorded the current local store schema as \(file.lastPathComponent). Commit it: TestFlight \
        and App Store builds keep their store on people's phones, and later schemas must open it.
        """)
    }

    private static func seed(
        _ model: NSManagedObjectModel,
        with sentinels: [String: [String: Any]],
        at url: URL
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
        let context = NSManagedObjectContext(.mainQueue)
        context.persistentStoreCoordinator = coordinator
        for (entityName, values) in sentinels {
            let object = NSEntityDescription.insertNewObject(forEntityName: entityName, into: context)
            for (attribute, value) in values {
                object.setValue(value, forKey: attribute)
            }
        }
        try context.save()
        try coordinator.remove(store)
    }

    private static func lostValues(
        expected sentinels: [String: [String: Any]],
        in current: NSManagedObjectModel,
        at url: URL,
        schema: String
    ) throws -> [String] {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: current)
        let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(.mainQueue)
        context.persistentStoreCoordinator = coordinator

        var problems: [String] = []
        let kept = sentinels.filter { !droppedProperties.contains($0.key) }
        for (entityName, values) in kept.sorted(by: { $0.key < $1.key }) {
            guard let entity = current.entities.first(where: {
                $0.name == entityName || $0.renamingIdentifier == entityName
            }) else {
                problems.append(
                    "\(entityName) from schema \(schema) has nowhere to go. If you renamed the class, "
                        + "keep its old name. If people's copies of it should be deleted, add "
                        + "\"\(entityName)\" to droppedProperties."
                )
                continue
            }
            let request = NSFetchRequest<NSManagedObject>(entityName: entity.name ?? entityName)
            guard let object = try context.fetch(request).first else {
                problems.append("\(entityName) from schema \(schema) lost its row.")
                continue
            }
            problems += lostValues(of: object, as: entity, entityName: entityName, expected: values, schema: schema)
        }
        return problems
    }

    private static func lostValues(
        of object: NSManagedObject,
        as entity: NSEntityDescription,
        entityName: String,
        expected values: [String: Any],
        schema: String
    ) -> [String] {
        var problems: [String] = []
        for (attribute, sentinel) in values.sorted(by: { $0.key < $1.key }) {
            let name = "\(entityName).\(attribute)"
            guard !droppedProperties.contains(name) else { continue }
            guard let target = entity.attributesByName.values.first(where: {
                $0.name == attribute || $0.renamingIdentifier == attribute
            }) else {
                problems.append(
                    "\(name) from schema \(schema) has nowhere to go. If you renamed it, add "
                        + "@Attribute(originalName: \"\(attribute)\"). If people's copies of it "
                        + "should be deleted, add \"\(name)\" to droppedProperties."
                )
                continue
            }
            let actual = object.value(forKey: target.name)
            if !SchemaFixture.matches(actual, sentinel) {
                problems.append(
                    "\(name) from schema \(schema) lost its value: it was \(sentinel) "
                        + "and is now \(actual.map { "\($0)" } ?? "nil")."
                )
            }
        }
        return problems
    }

    private static func removeStoreFiles(at url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
}

private struct SchemaFixture {
    let name: String
    let model: NSManagedObjectModel

    /// The scheme passes the source folder, because the agent build maps source paths out of `#filePath`.
    static let directory = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["PAEONIA_IOS_SOURCE_ROOT"] ?? "/missing",
        isDirectory: true
    )
    .appendingPathComponent("PaeoniaAppTests/Sync/LocalStoreSchemas", isDirectory: true)

    static func currentModel() throws -> NSManagedObjectModel {
        try #require(NSManagedObjectModel.makeManagedObjectModel(for: PaeoniaLocalStore.models))
    }

    static func recorded() throws -> [SchemaFixture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return try files
            .filter { $0.pathExtension == "plist" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { file in
                let model = try NSKeyedUnarchiver.unarchivedObject(
                    ofClass: NSManagedObjectModel.self,
                    from: Data(contentsOf: file)
                )
                return SchemaFixture(name: file.lastPathComponent, model: try #require(model))
            }
    }

    static func record(_ model: NSManagedObjectModel) throws -> URL {
        let hashes = model.entityVersionHashesByName
        var digest = SHA256()
        for key in hashes.keys.sorted() {
            digest.update(data: Data(key.utf8))
            digest.update(data: hashes[key] ?? Data())
        }
        let prefix = digest.finalize().prefix(6).map { String(format: "%02x", $0) }.joined()

        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.outputFormat = .binary
        archiver.encode(model, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(prefix).plist")
        try archiver.encodedData.write(to: file)
        return file
    }

    /// One value per attribute, distinct across the model, so a value that moved to the
    /// wrong attribute shows up.
    static func sentinels(for model: NSManagedObjectModel) -> (values: [String: [String: Any]], problems: [String]) {
        var values: [String: [String: Any]] = [:]
        var problems: [String] = []
        var index = 0
        for entity in model.entities.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
            let entityName = entity.name ?? ""
            if !entity.relationshipsByName.isEmpty {
                problems.append("\(entityName) has relationships, and the seeder needs to learn them.")
            }
            for (attributeName, attribute) in entity.attributesByName.sorted(by: { $0.key < $1.key }) {
                index += 1
                if let value = sentinel(for: attribute, entity: entityName, index: index) {
                    values[entityName, default: [:]][attributeName] = value
                } else {
                    problems.append(
                        "\(entityName).\(attributeName) has attribute type \(attribute.attributeType.rawValue), "
                            + "and the seeder needs to learn it."
                    )
                }
            }
        }
        return (values, problems)
    }

    static func matches(_ actual: Any?, _ sentinel: Any) -> Bool {
        guard let actual else { return false }
        return (actual as AnyObject).isEqual(sentinel)
    }

    private static func sentinel(for attribute: NSAttributeDescription, entity: String, index: Int) -> Any? {
        let label = "\(entity).\(attribute.name)"
        switch attribute.attributeType {
        case .stringAttributeType:
            return label
        case .binaryDataAttributeType:
            return Data(label.utf8)
        case .dateAttributeType:
            return Date(timeIntervalSince1970: 1_000_000_000 + Double(index) * 86_400)
        case .UUIDAttributeType:
            return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))
        case .URIAttributeType:
            return URL(string: "https://example.com/\(entity)/\(attribute.name)")
        case .transformableAttributeType:
            return [7] as NSArray
        default:
            return numberSentinel(for: attribute.attributeType, index: index)
        }
    }

    private static func numberSentinel(for type: NSAttributeType, index: Int) -> Any? {
        switch type {
        case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType:
            return NSNumber(value: index)
        case .doubleAttributeType, .floatAttributeType:
            return NSNumber(value: Double(index) + 0.5)
        case .decimalAttributeType:
            return NSDecimalNumber(string: "\(index).5")
        case .booleanAttributeType:
            return NSNumber(value: true)
        default:
            return nil
        }
    }
}
