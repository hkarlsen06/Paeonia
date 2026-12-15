import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportPartTests {
    private typealias Row = DataExportFixture.Row

    /// Recompute the outer digest to exercise parser defenses after storage integrity has passed.
    private func rewritten(
        _ part: Data,
        amend: (inout Row, inout Data) throws -> Void
    ) throws -> Data {
        let length = part.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let data = part.dropFirst(4).prefix(length)
        var header = try #require(JSONSerialization.jsonObject(with: data) as? Row)
        var body = Data(part.dropFirst(4 + length))
        try amend(&header, &body)
        let after = try JSONSerialization.data(withJSONObject: header)
        var count = UInt32(after.count).bigEndian
        var result = withUnsafeBytes(of: &count) { Data($0) }
        result.append(after)
        result.append(body)
        return result
    }

    @Test func strictlyChecksPartIdentityAndScope() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        let swaps: [(String, Any)] = [
            ("user_id", fixture.pair.bob.id.encryptionID), ("export_id", UUID().encryptionID),
            ("scope_hash", String(repeating: "0", count: 64)), ("part_number", 2), ("part_count", 2),
            ("version", 2)
        ]
        for (key, substitute) in swaps {
            let changed = try rewritten(part) { header, _ in header[key] = substitute }
            await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(changed) }
        }
    }

    @Test func rejectsMalformedEntryLengthsAndTrailingData() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        for size in [-1, 0, 1, 19_999, Int.max] {
            let changed = try rewritten(part) { header, _ in
                var entries = try #require(header["entries"] as? [Row])
                entries[2]["size"] = size
                header["entries"] = entries
            }
            await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(changed) }
        }
        let trailing = try rewritten(part) { header, body in
            var entries = try #require(header["entries"] as? [Row])
            entries[2]["bytes"] = try #require(entries[2]["bytes"] as? Int) + 1
            header["entries"] = entries
            body.append(0)
        }
        for bad in [trailing, part + Data([0]), Data(part.dropLast()), Data(repeating: 255, count: 8)] {
            await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(bad) }
        }
    }

    @Test func enforcesUniqueArchivePathsIgnoringCase() throws {
        let workspace = try DataExportWorkspace()
        let zip = try DataExportZIP(url: workspace.directory.appending(path: "copy.zip"))
        try zip.add(Data("first".utf8), path: "chat/messages.json")
        for path in ["chat/messages.json", "chat/Messages.JSON"] {
            #expect(throws: DataExportServiceError.integrity) {
                try zip.add(Data("second".utf8), path: path)
            }
        }
    }
}
