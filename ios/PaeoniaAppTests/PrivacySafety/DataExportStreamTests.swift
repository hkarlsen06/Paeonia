import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportStreamTests {
    enum Interruption: CaseIterable, Sendable {
        case diskFull
        case cancel
        case revoked
        case finalTag

        func interrupt(_ encryption: PaeoniaEncryption) throws {
            switch self {
            case .diskFull: throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            case .cancel: withUnsafeCurrentTask { $0?.cancel() }
            case .revoked: encryption.lock()
            case .finalTag: break
            }
        }

        func matches(_ error: Error) -> Bool {
            switch self {
            case .diskFull: (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == ENOSPC
            case .cancel: error is CancellationError
            case .revoked: error as? ContentProtectionError == .locked
            case .finalTag: error is CryptoKitError
            }
        }
    }

    @Test(arguments: Interruption.allCases)
    func interruptionAfterFirstAuthenticatedSegmentRollsBackPlaintext(_ failure: Interruption) async throws {
        // Confine real task cancellation to a child so the assertions run in all four cases.
        let directory = try await Task { try interrupted(failure) }.value
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    private func interrupted(_ failure: Interruption) throws -> URL {
        let fixture = DataExportFixture()
        let workspace = try DataExportWorkspace()
        let upload = try DataExportMediaTests.Drawing(fixture).upload
        let file = workspace.directory.appending(path: "private.zip")
        let source = workspace.staging.appending(path: "part")
        var bytes = upload.data
        if failure == .finalTag { bytes[bytes.count - 1] ^= 1 }
        try bytes.write(to: source, options: DataExportWorkspace.writeOptions)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let zip = try DataExportZIP(url: file)
        try zip.add(Data("prior entry".utf8), path: "README.md")
        let clean = try Data(contentsOf: file)
        var segments = 0
        do {
            try zip.add(path: "files/first.pkdrawing") { write in
                try EncryptedMedia.openForExport(
                    .init(input: input, byteCount: bytes.count), reference: upload.reference,
                    requester: fixture.pair.alice.id, encryption: fixture.encryption
                ) { chunk in
                    try write(chunk)
                    segments += 1
                    // The failure must happen after the output has real plaintext to remove.
                    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    #expect((size ?? 0) > 1_000_000)
                    try failure.interrupt(fixture.encryption)
                }
            }
            Issue.record("Published a partial drawing")
        } catch {
            #expect(failure.matches(error))
        }
        #expect(segments == 1)
        #expect(try Data(contentsOf: file) == clean)
        return workspace.directory
    }

    @Test func readsOnlyTheDeclaredMediaSliceInAMultipartContainer() throws {
        let fixture = DataExportFixture()
        let workspace = try DataExportWorkspace()
        defer { workspace.remove() }
        let source = workspace.staging.appending(path: "part")
        let drawing = try DataExportMediaTests.Drawing(fixture)
        let suffix = Data("next-row".utf8)
        try (drawing.upload.data + suffix).write(to: source, options: DataExportWorkspace.writeOptions)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let zip = try DataExportZIP(url: workspace.directory.appending(path: "output.zip"))
        try zip.add(path: "files/drawing.pkdrawing") { write in
            try EncryptedMedia.openForExport(
                .init(input: input, byteCount: drawing.upload.data.count), reference: drawing.upload.reference,
                requester: fixture.pair.alice.id, encryption: fixture.encryption, write: write
            )
        }
        try zip.finish()
        #expect(try input.readToEnd() == suffix)
        let paths = try FileManager.default.contentsOfDirectory(atPath: workspace.staging.path)
        #expect(paths == ["part"])
    }
}
