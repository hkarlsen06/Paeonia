import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetProjectionTests {
    @Test func privateFilesAreBoundToTheirContainerPathAndCurrentKey() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "Widget/previews")
        let preview = directory.appending(path: "small-1.png")
        let other = directory.appending(path: "large-1.png")
        let metadata = root.appending(path: "Widget/current.json")
        let keys = WidgetProjectionKeychain.previews(in: root)
        defer {
            try? keys.remove()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(keys.account == WidgetProjectionKeychain.previews(in: root).account)
        let marker = Data("PRIVATE-WIDGET-MARKER-37e4".utf8)
        try WidgetProjection.write(marker, to: preview, in: root)
        let sealed = try Data(contentsOf: preview)
        #expect(!sealed.contains(marker))
        #expect(try WidgetProjection.read(preview, in: root) == marker)
        try sealed.write(to: other)
        #expect(throws: (any Error).self) { try WidgetProjection.read(other, in: root) }
        try marker.write(to: metadata)
        #expect(throws: (any Error).self) { try WidgetProjection.read(metadata, in: root) }
        try sealed.dropLast().write(to: preview)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        try sealed.write(to: preview)
        try keys.remove()
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        try WidgetProjection.write(marker, to: metadata, in: root)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        #expect(try WidgetProjection.read(metadata, in: root) == marker)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: directory) }
    }

    @Test func theSameKeyIsRemovedAfterDeletingThePreviewDirectory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let preview = root.appending(path: "Local/Avatars")
        let initial = WidgetProjectionKeychain.previews(in: preview)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: preview, withIntermediateDirectories: true)
        let written = WidgetProjectionKeychain.previews(in: preview)
        defer { try? written.remove() }
        _ = try written.forWriting()
        try files.removeItem(at: root)
        let after = WidgetProjectionKeychain.previews(in: preview)
        #expect(initial.account == written.account)
        #expect(after.account == written.account)
        try after.remove()
        #expect(throws: (any Error).self) { try written.read() }
    }

    @Test func symbolicLinksCannotSubstituteAValidButDifferentPreview() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "Widget/previews")
        let original = directory.appending(path: "small-1.png")
        let other = directory.appending(path: "small-2.png")
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try WidgetProjection.write(Data([1]), to: original, in: root)
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: original)
        #expect(throws: (any Error).self) { try WidgetProjection.read(other, in: root) }
        #expect(throws: (any Error).self) { try WidgetProjection.write(Data([2]), to: other, in: root) }
    }

    @Test func creatingAPreviewRefusesLinkedDirectoriesAndDanglingLinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let actual = root.appending(path: "Widget/original")
        let directory = root.appending(path: "Widget/previews")
        let original = actual.appending(path: "small-1.png")
        let preview = directory.appending(path: "small-1.png")
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? files.removeItem(at: root)
        }
        try files.createDirectory(at: actual, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: directory, withDestinationURL: actual)
        #expect(throws: CocoaError.self) { try WidgetProjection.write(Data([1]), to: preview, in: root) }
        #expect(!files.fileExists(atPath: original.path))
        try files.removeItem(at: directory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: preview, withDestinationURL: original)
        #expect(throws: CocoaError.self) { try WidgetProjection.write(Data([2]), to: preview, in: root) }
        #expect(try files.destinationOfSymbolicLink(atPath: preview.path) == original.path)
        try files.removeItem(at: preview)
        try WidgetProjection.write(Data([3]), to: preview, in: root)
        #expect(try WidgetProjection.read(preview, in: root) == Data([3]))
    }
}
