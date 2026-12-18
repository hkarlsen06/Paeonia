import Darwin
import Foundation
import OSLog
import Synchronization

/// Logs at `.notice`, in every build, when the main thread stops answering for a few seconds, with
/// the main thread's stack. PushKit hands VoIP pushes to the main queue (`CallPushRegistry`), so a
/// stuck main thread misses a call and leaves nothing of its own in the log. One phone stayed stuck
/// for eight minutes after a launch from a notification, and a call to it never rang.
///
/// Its own thread sends the main queue a ping each second. A ping that has waited `firstReport`
/// is a stall. The thread then suspends the main thread for a moment, reads its registers, walks its
/// frame pointers and logs the return addresses. It logs the stack again at 10 and 30 seconds and
/// each minute after, so a stack that stays the same shows a wait, and one that changes shows work
/// that never yields. When the main thread answers again, it logs how long the stall lasted.
///
/// A main thread that waits on a lock shows only the wait. With each stack it also logs the app's
/// other threads that wait on a lock or a file lock, or run app code, so the holder shows too.
/// Idle threads are left out. Until a stall, this costs only a lookup of a few symbols at start.
nonisolated final class MainThreadWatchdog: Sendable {
    enum Event: Sendable, Equatable {
        /// The main thread has not answered for `seconds`. `stack` holds its return addresses,
        /// innermost first, and is empty when the stack couldn't be read. `threads` holds the
        /// other threads it may be waiting for.
        case stalled(seconds: Int, stack: [UInt], threads: [ThreadStack])
        case answered(afterSeconds: Int)
    }

    /// Another thread's return addresses, innermost first. `ids` are the thread IDs the unified log
    /// prints after the process ID, so a thread's own log lines can be found. Threads with the same
    /// stack, such as a pool's idle workers, share one entry.
    struct ThreadStack: Sendable, Equatable {
        var ids: [UInt64]
        let name: String
        let stack: [UInt]
    }

    private static let shared = MainThreadWatchdog(report: log)
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "MainThread")

    private let firstReport: TimeInterval
    private let tick: TimeInterval
    private let report: @Sendable (Event) -> Void
    private let isStarted = Atomic(false)
    /// The newest ping the main queue has run.
    private let answered = Atomic<UInt64>(0)

    init(
        firstReport: TimeInterval = 3,
        tick: TimeInterval = 1,
        report: @escaping @Sendable (Event) -> Void
    ) {
        self.firstReport = firstReport
        self.tick = tick
        self.report = report
    }

    /// Starts the app's watchdog. Later calls do nothing.
    @MainActor
    static func start() {
        shared.start()
    }

    /// Runs on the main thread, which it reads as the thread to watch.
    @MainActor
    func start() {
        guard isStarted.compareExchange(expected: false, desired: true, ordering: .relaxed).exchanged else { return }
        let main = ThreadSampler.Target.current()
        let thread = Thread { [self] in watch(main) }
        thread.name = "no.paeonia.app.main-thread-watchdog"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func watch(_ main: ThreadSampler.Target) {
        let sampler = ThreadSampler(main)
        // The first read runs the sampling code once while nothing is stuck, so a later read finds
        // everything it needs already loaded.
        _ = sampler.stack()
        var sent: UInt64 = 0
        var pingedAt: UInt64?
        var nextReport = firstReport
        var lastTick = DispatchTime.now().uptimeNanoseconds
        while true {
            Thread.sleep(forTimeInterval: tick)
            let now = DispatchTime.now().uptimeNanoseconds
            defer { lastTick = now }
            // A tick far longer than asked for means iOS suspended the app, main thread included.
            if Self.seconds(now - lastTick) > tick * 3 {
                pingedAt = nil
            }
            if let since = pingedAt {
                let waited = Self.seconds(now - since)
                if answered.load(ordering: .acquiring) >= sent {
                    pingedAt = nil
                    if waited >= firstReport {
                        report(.answered(afterSeconds: Int(waited.rounded())))
                    }
                } else if waited >= nextReport {
                    let stack = sampler.stack()
                    report(.stalled(seconds: Int(waited.rounded()), stack: stack, threads: sampler.otherThreads()))
                    nextReport = Self.reportTime(after: nextReport)
                }
            }
            if pingedAt == nil {
                sent += 1
                let ping = sent
                pingedAt = now
                nextReport = firstReport
                DispatchQueue.main.async { [self] in
                    answered.store(ping, ordering: .releasing)
                }
            }
        }
    }

    private static func reportTime(after seconds: TimeInterval) -> TimeInterval {
        switch seconds {
        case ..<10: 10
        case ..<30: 30
        default: seconds + 60
        }
    }

    private static func seconds(_ nanoseconds: UInt64) -> TimeInterval {
        TimeInterval(nanoseconds) / 1_000_000_000
    }
}

// MARK: Logging

nonisolated extension MainThreadWatchdog {
    /// Frames per log line, so a line stays under the unified log's limit for one message.
    private static let framesPerLine = 8
    /// Where this image is loaded, read without asking dyld.
    private static let appBase = UInt(bitPattern: #dsohandle)

    private static func log(_ event: Event) {
        switch event {
        case let .answered(seconds):
            logger.notice("main thread answered after \(seconds) s")
        case let .stalled(seconds, stack, threads):
            // The raw lines come first and need no dyld lock. `dladdr` below takes it, so if a
            // stuck thread holds it, these lines are all that gets out.
            let app = "0x" + String(appBase, radix: 16)
            if stack.isEmpty {
                logger.notice("main thread stalled \(seconds) s, stack unreadable")
            } else {
                logger.notice(
                    "main thread stalled \(seconds) s, app at \(app, privacy: .public): \(raw(stack), privacy: .public)"
                )
            }
            for thread in threads {
                let line = "\(label(thread)): \(raw(thread.stack))"
                logger.notice("main thread stalled \(seconds) s, \(line, privacy: .public)")
            }
            logLines(of: stack, as: "main thread stalled \(seconds) s, stack")
            for thread in threads {
                logLines(of: thread.stack, as: "main thread stalled \(seconds) s, \(label(thread)) stack")
            }
        }
    }

    private static func raw(_ stack: [UInt]) -> String {
        stack.map { "0x" + String($0, radix: 16) }.joined(separator: " ")
    }

    /// `thread 0x19b66`, as the unified log writes thread IDs, or `3 threads 0x19b66 ...` for a
    /// shared stack, and the name of the first one when it has one.
    private static func label(_ thread: ThreadStack) -> String {
        let shown = thread.ids.prefix(4).map { "0x" + String($0, radix: 16) }.joined(separator: " ")
        let more = thread.ids.count > 4 ? " +\(thread.ids.count - 4)" : ""
        let ids = (thread.ids.count == 1 ? "thread " : "\(thread.ids.count) threads ") + shown + more
        return thread.name.isEmpty ? ids : "\(ids) \(thread.name)"
    }

    private static func logLines(of stack: [UInt], as prefix: String) {
        let frames = stack.enumerated().map { "#\($0) \(describe($1))" }
        let lines = stride(from: 0, to: frames.count, by: framesPerLine).map {
            frames[$0..<min($0 + framesPerLine, frames.count)].joined(separator: " | ")
        }
        for (index, line) in lines.enumerated() {
            logger.notice("\(prefix, privacy: .public) \(index + 1)/\(lines.count): \(line, privacy: .public)")
        }
    }

    /// The address as its image and offset, such as `PaeoniaApp+0x1a2b3c`, which `atos` reads with
    /// the build's dSYM, and the nearest symbol `dladdr` knows, when it knows one.
    static func describe(_ address: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let base = info.dli_fbase else {
            return "0x" + String(address, radix: 16)
        }
        let image = info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?"
        var text = "\(image)+0x\(String(address - UInt(bitPattern: base), radix: 16))"
        if let symbol = info.dli_sname, let start = info.dli_saddr {
            text += " \(String(cString: symbol).prefix(120))+\(address - UInt(bitPattern: start))"
        }
        return text
    }
}

// MARK: Reading stacks

/// Reads threads' return addresses from another thread. Its buffer is allocated up front, because
/// a suspended thread may hold the allocator's lock, and nothing between suspend and resume may
/// allocate or take a lock.
nonisolated private final class ThreadSampler {
    private static let maxFrames = 128
    /// Different stacks logged at most, so one stall cannot flood the log.
    private static let maxThreads = 24
    /// How far above its stack pointer a thread's frames may lie, when its stack bounds are unknown.
    private static let stackReach: UInt = 8 << 20
    /// Clears pointer signatures from return addresses that system code stores signed.
    private static let addressMask: UInt = 0x0000_000F_FFFF_FFFF

    /// A thread and where its stack lies.
    struct Target: Sendable {
        let thread: thread_act_t
        let stackTop: UInt
        let stackBottom: UInt

        /// The calling thread.
        static func current() -> Self {
            let thread = pthread_self()
            let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
            return Self(
                thread: pthread_mach_thread_np(thread),
                stackTop: top,
                stackBottom: top - UInt(pthread_get_stacksize_np(thread))
            )
        }
    }

    private let main: Target
    private let frames = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)
    /// Where the kernel calls that wait for a lock or a file lock start. Waits on a condition, a
    /// semaphore or a timer are left out, because idle system threads sit in them.
    private let waits: [UInt]
    /// This app's code, so a thread that runs it, or waits under it, can be told from an idle one.
    private let app: Range<UInt>

    init(_ main: Target) {
        self.main = main
        // dlsym takes the dyld lock, so this runs once at start, while nothing is stuck.
        let names = [
            "__psynch_mutexwait", "__psynch_rw_rdlock", "__psynch_rw_wrlock", "__ulock_wait", "__ulock_wait2",
            "flock", "__fcntl"
        ]
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        waits = names.compactMap { dlsym(everywhere, $0).map { UInt(bitPattern: $0) & Self.addressMask } }
        app = Self.appCode()
    }

    deinit {
        frames.deallocate()
    }

    func stack() -> [UInt] {
        let count = capture(main.thread, within: main.stackBottom..<main.stackTop)
        return Array(UnsafeBufferPointer(start: frames, count: count))
    }

    /// The threads other than main and this one that wait in one of `waits` or have app code on
    /// their stack. Idle pool threads and run loops have neither.
    func otherThreads() -> [MainThreadWatchdog.ThreadStack] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
        let watchdog = mach_thread_self()
        defer {
            for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[index]) }
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride)
            )
            mach_port_deallocate(mach_task_self_, watchdog)
        }
        var found: [MainThreadWatchdog.ThreadStack] = []
        for index in 0..<Int(count) {
            let thread = list[index]
            guard thread != watchdog, thread != main.thread else { continue }
            let stack = Array(UnsafeBufferPointer(start: frames, count: capture(thread, within: nil)))
            guard let innermost = stack.first else { continue }
            let waiting = waits.contains { innermost >= $0 && innermost < $0 + 64 }
            guard waiting || stack.contains(where: app.contains) else { continue }
            let (id, name) = Self.identity(of: thread)
            if let same = found.firstIndex(where: { $0.stack == stack }) {
                found[same].ids.append(id)
            } else if found.count < Self.maxThreads {
                found.append(.init(ids: [id], name: name, stack: stack))
            }
        }
        return found
    }

    /// Reads the thread's frames into `frames`. Nil `bounds` means the stack runs up from the
    /// stack pointer, at most `stackReach`.
    private func capture(_ thread: thread_act_t, within bounds: Range<UInt>?) -> Int {
        #if arch(arm64)
        guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(thread) }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(
            MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size
        )
        let read = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) { words in
                thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), words, &stateCount)
            }
        }
        guard read == KERN_SUCCESS else { return 0 }
        let stackPointer = UInt(state.__sp)
        return walk(
            programCounter: UInt(state.__pc) & Self.addressMask,
            linkRegister: UInt(state.__lr) & Self.addressMask,
            framePointer: UInt(state.__fp),
            within: bounds ?? stackPointer..<stackPointer &+ Self.stackReach
        )
        #else
        return 0
        #endif
    }

    /// Follows the chain of frame records up the suspended stack. A function that makes no frame of
    /// its own, such as a system call's wrapper, keeps its caller only in the link register.
    private func walk(
        programCounter: UInt, linkRegister: UInt, framePointer start: UInt, within stack: Range<UInt>
    ) -> Int {
        frames[0] = programCounter
        var count = 1
        var framePointer = start
        var record: (UInt, UInt) = (0, 0)
        while count < Self.maxFrames, framePointer & 0x7 == 0, stack.contains(framePointer) {
            var size: vm_size_t = 0
            let copied = withUnsafeMutablePointer(to: &record) { pointer in
                vm_read_overwrite(
                    mach_task_self_, vm_address_t(framePointer), vm_size_t(MemoryLayout<(UInt, UInt)>.size),
                    vm_address_t(UInt(bitPattern: pointer)), &size
                )
            }
            guard copied == KERN_SUCCESS else { break }
            let returnAddress = record.1 & Self.addressMask
            guard returnAddress != 0 else { break }
            if count == 1, linkRegister != 0, linkRegister != returnAddress {
                frames[count] = linkRegister
                count += 1
            }
            frames[count] = returnAddress
            count += 1
            // Each caller's frame sits higher on the stack.
            guard record.0 > framePointer else { break }
            framePointer = record.0
        }
        if count == 1, linkRegister != 0 {
            frames[count] = linkRegister
            count += 1
        }
        return min(count, Self.maxFrames)
    }

    /// The system-wide thread ID and the thread's name, read from the kernel without its locks.
    private static func identity(of thread: thread_act_t) -> (id: UInt64, name: String) {
        var identifier = thread_identifier_info_data_t()
        var extended = thread_extended_info_data_t()
        let id = info(thread, THREAD_IDENTIFIER_INFO, &identifier) ? identifier.thread_id : 0
        let name = info(thread, THREAD_EXTENDED_INFO, &extended) ? text(extended.pth_name) : ""
        return (id, name)
    }

    private static func info<Info>(_ thread: thread_act_t, _ flavor: Int32, _ value: inout Info) -> Bool {
        var count = mach_msg_type_number_t(MemoryLayout<Info>.size / MemoryLayout<natural_t>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(flavor), $0, &count)
            }
        } == KERN_SUCCESS
    }

    /// A C string kept in a fixed-size array.
    private static func text<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) ?? "" }
    }

    /// The address range of this image's `__TEXT` segment, which holds its code.
    private static func appCode() -> Range<UInt> {
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var command = #dsohandle + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.pointee.ncmds {
            let load = command.loadUnaligned(as: load_command.self)
            if load.cmd == LC_SEGMENT_64 {
                let segment = command.loadUnaligned(as: segment_command_64.self)
                if text(segment.segname) == "__TEXT" {
                    let base = UInt(bitPattern: #dsohandle)
                    return base..<base + UInt(segment.vmsize)
                }
            }
            command += Int(load.cmdsize)
        }
        return 0..<0
    }
}
