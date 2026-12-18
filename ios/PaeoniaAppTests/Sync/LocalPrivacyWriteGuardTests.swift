import Foundation
import Testing
@testable import PaeoniaApp

struct LocalPrivacyWriteGuardTests {
    /// A widget extension that iOS suspends while it holds the file lock keeps it until it runs
    /// again. Writers give up, and removing private files goes ahead anyway.
    @Test func aWidgetFileLockHeldElsewhereEndsTheWaitButNotARemoval() throws {
        let container = try Self.temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let holding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        Self.run {
            try? WidgetPayloadFileLock.withExclusiveAccess(in: container) {
                holding.signal()
                _ = release.wait(timeout: .now() + 10)
            }
        }
        defer { release.signal() }
        #expect(holding.wait(timeout: .now() + 5) == .success)

        #expect(throws: WidgetPayloadFileLock.Busy.self) {
            try WidgetPayloadFileLock.withExclusiveAccess(in: container, waitingAtMost: .milliseconds(100)) {}
        }
        #expect(try WidgetPayloadFileLock.removing(in: container) { true })
    }

    /// At the test's own priority, so its waits on these threads are no priority inversion.
    private static func run(_ block: @escaping @Sendable () -> Void) {
        let thread = Thread(block: block)
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private static func temporaryContainer() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "privacy-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
