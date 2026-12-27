import Foundation
import os
import Testing
@testable import PaeoniaApp

/// Each test uses its own guard, so a regression strands only its own threads.
struct LocalPrivacyWriteGuardTests {
    /// The cycle that froze a phone. Saving a widget drawing's description checks the token while
    /// it holds the widget file lock, and the widget publishers take that lock inside a write. When
    /// the guard held its lock across the write, each waited for the other, and the main thread's
    /// next `token` waited behind both.
    @Test func aCheckUnderTheWidgetFileLockDoesNotWaitForAWriteThatWaitsForThatLock() throws {
        let privacy = LocalPrivacyWriteGuard()
        let container = try Self.temporaryContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let owner = UUID()
        let token = privacy.token(ownerUserID: owner)
        let holding = DispatchSemaphore(value: 0)
        let writing = DispatchSemaphore(value: 0)
        let checked = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let published = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let done = DispatchGroup()

        done.enter()
        Self.run {
            let current = try? WidgetPayloadFileLock.withExclusiveAccess(in: container) {
                holding.signal()
                _ = writing.wait(timeout: .now() + 5)
                return privacy.isCurrent(token)
            }
            checked.withLock { $0 = current }
            done.leave()
        }
        done.enter()
        Self.run {
            let wrote = try? privacy.write(ownerUserID: owner, token: token) {
                writing.signal()
                _ = holding.wait(timeout: .now() + 5)
                return try WidgetPayloadFileLock.withExclusiveAccess(
                    in: container, waitingAtMost: .seconds(5)
                ) { true }
            }
            published.withLock { $0 = wrote }
            done.leave()
        }

        #expect(done.wait(timeout: .now() + 20) == .success)
        #expect(checked.withLock { $0 } == true)
        #expect(published.withLock { $0 } == true)
    }

    /// The main thread takes tokens. A body that runs, or waits, holds none of them up, and a
    /// body can check or nest a write of its own.
    @Test func aRunningWriteHoldsUpNoTokenCheckOrNestedWrite() {
        let privacy = LocalPrivacyWriteGuard()
        let owner = UUID()
        let token = privacy.token(ownerUserID: owner)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let nested = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let answered = DispatchSemaphore(value: 0)

        Self.run {
            _ = try? privacy.write(ownerUserID: owner, token: token) {
                let inner = try? privacy.write(ownerUserID: owner, token: privacy.token(ownerUserID: owner)) {
                    privacy.isCurrent(token)
                }
                nested.withLock { $0 = inner }
                entered.signal()
                _ = release.wait(timeout: .now() + 10)
            }
        }
        let bodyRan = entered.wait(timeout: .now() + 5) == .success
        Self.run {
            _ = privacy.token(ownerUserID: owner)
            _ = privacy.isCurrent(token)
            answered.signal()
        }
        let didAnswer = answered.wait(timeout: .now() + 5) == .success
        release.signal()

        #expect(bodyRan)
        #expect(nested.withLock { $0 } == true)
        #expect(didAnswer)
    }

    /// The privacy guarantee. From the purge's start every earlier token is refused, and the purge
    /// goes on only after the writes that passed their check have landed.
    @Test(.timeLimit(.minutes(1)))
    func aPurgeStartsAfterTheWritesThatPassedTheirCheckAndRefusesTheRest() async throws {
        let privacy = LocalPrivacyWriteGuard()
        let owner = UUID()
        let earlier = privacy.token(ownerUserID: owner)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let events = OSAllocatedUnfairLock<[String]>(initialState: [])

        Self.run {
            _ = try? privacy.write(ownerUserID: owner, token: earlier) {
                entered.signal()
                _ = release.wait(timeout: .now() + 10)
                events.withLock { $0.append("write landed") }
            }
        }
        #expect(Self.wait(for: entered))
        let purge = Task {
            await privacy.startPurge(ownerUserID: owner)
            events.withLock { $0.append("purge started") }
        }
        while privacy.isCurrent(earlier) { try await Task.sleep(for: .milliseconds(5)) }

        #expect(throws: LocalPrivacyWriteGuard.WriteError.purged) {
            try privacy.write(ownerUserID: owner, token: earlier) {}
        }
        #expect(events.withLock { $0 }.isEmpty)
        release.signal()
        await purge.value
        #expect(events.withLock { $0 } == ["write landed", "purge started"])
        #expect(try privacy.write(ownerUserID: owner, token: privacy.token(ownerUserID: owner)) { true })
    }

    /// A lapsed subscription keeps what the person made, so a photo on its way still saves. The end
    /// of the relationship refuses it, after waiting for the one that is being saved.
    @Test(.timeLimit(.minutes(1)))
    func aLapseLetsThePersonsOwnWorkThroughAndAnEndRefusesIt() async throws {
        let privacy = LocalPrivacyWriteGuard()
        let owner = UUID()
        let downloaded = privacy.token(ownerUserID: owner)
        let made = privacy.ownWorkToken(ownerUserID: owner)

        await privacy.startPurge(ownerUserID: owner, keepsOwnWork: true)
        #expect(!privacy.isCurrent(downloaded))
        #expect(privacy.isCurrent(made))

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        Self.run {
            _ = try? privacy.write(ownerUserID: owner, token: made) {
                entered.signal()
                _ = release.wait(timeout: .now() + 10)
                events.withLock { $0.append("photo saved") }
            }
        }
        #expect(Self.wait(for: entered))
        let end = Task {
            await privacy.startPurge(ownerUserID: owner)
            events.withLock { $0.append("purge started") }
        }
        while privacy.isCurrent(made) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(events.withLock { $0 }.isEmpty)
        release.signal()
        await end.value

        #expect(events.withLock { $0 } == ["photo saved", "purge started"])
        #expect(throws: LocalPrivacyWriteGuard.WriteError.purged) {
            try privacy.write(ownerUserID: owner, token: made) {}
        }
    }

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
        #expect(WidgetPayloadFileLock.removing(in: container, waitingAtMost: .milliseconds(100)) { true })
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

    private static func wait(for semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 5) == .success
    }
}
