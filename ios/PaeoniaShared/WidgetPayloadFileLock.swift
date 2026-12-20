import Darwin
import Foundation

/// App and widget writers share this lock. Keep it outside Widget/, which privacy purges remove.
///
/// iOS can suspend the widget extension, or the app, while it holds the lock, and it stays held until
/// that process runs again. So nobody waits for it without a limit. A writer gives up with `Busy`.
nonisolated enum WidgetPayloadFileLock {
    /// Another process or thread held the lock for the whole wait.
    struct Busy: Error {}

    /// Writers hold the lock for a few milliseconds of file work.
    static let wait: Duration = .seconds(2)

    static func withExclusiveAccess<Result>(
        in containerURL: URL, waitingAtMost limit: Duration = wait, _ body: () throws -> Result
    ) throws -> Result {
        let descriptor = try acquire(in: containerURL, waitingAtMost: limit)
        defer { release(descriptor) }
        return try body()
    }

    /// Non-blocking async variant that yields with `Task.sleep` instead of blocking the
    /// calling thread with `usleep`, and runs the file work off the caller's actor.
    @concurrent
    static func withExclusiveAccessAsync<Result: Sendable>(
        in containerURL: URL, waitingAtMost limit: Duration = wait, _ body: @Sendable () throws -> Result
    ) async throws -> Result {
        let descriptor = try await acquireAsync(in: containerURL, waitingAtMost: limit)
        defer { release(descriptor) }
        return try body()
    }

    /// For a body that only removes widget files. Removing a file never shows anything private,
    /// so when the lock stays busy, or can't be taken at all, it runs without the lock rather than
    /// leave the files in place.
    static func removing<Result>(
        in containerURL: URL, waitingAtMost limit: Duration = wait, _ body: () throws -> Result
    ) rethrows -> Result {
        let descriptor = try? acquire(in: containerURL, waitingAtMost: limit)
        defer { descriptor.map(release) }
        return try body()
    }

    private static func acquire(in containerURL: URL, waitingAtMost limit: Duration) throws -> Int32 {
        let path = containerURL.appendingPathComponent(".widget-payload.lock").path
        let descriptor = Darwin.open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            try lock(descriptor, waitingAtMost: limit)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    private static func acquireAsync(in containerURL: URL, waitingAtMost limit: Duration) async throws -> Int32 {
        let path = containerURL.appendingPathComponent(".widget-payload.lock").path
        let descriptor = Darwin.open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            try await lockAsync(descriptor, waitingAtMost: limit)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    private static func release(_ descriptor: Int32) {
        flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    private static func lock(_ descriptor: Int32, waitingAtMost limit: Duration) throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        var pause: useconds_t = 1_000
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            guard error == EWOULDBLOCK || error == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
            guard clock.now < deadline else { throw Busy() }
            if error == EWOULDBLOCK {
                usleep(pause)
                pause = min(pause * 2, 20_000)
            }
        }
    }

    private static func lockAsync(_ descriptor: Int32, waitingAtMost limit: Duration) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        var pauseMicros: Int64 = 1_000
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            guard error == EWOULDBLOCK || error == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
            guard clock.now < deadline else { throw Busy() }
            if error == EWOULDBLOCK {
                try await Task.sleep(for: .microseconds(pauseMicros))
                pauseMicros = min(pauseMicros * 2, 20_000)
            }
        }
    }
}
