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
nonisolated final class MainThreadWatchdog: Sendable {
    enum Event: Sendable, Equatable {
        /// The main thread has not answered for `seconds`. `stack` holds its return addresses,
        /// innermost first, and is empty when the stack couldn't be read.
        case stalled(seconds: Int, stack: [UInt])
        case answered(afterSeconds: Int)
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
        let main = MainThreadSampler.Target.current()
        let thread = Thread { [self] in watch(main) }
        thread.name = "no.paeonia.app.main-thread-watchdog"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func watch(_ main: MainThreadSampler.Target) {
        let sampler = MainThreadSampler(main)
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
                    report(.stalled(seconds: Int(waited.rounded()), stack: sampler.stack()))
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
        case let .stalled(seconds, stack) where stack.isEmpty:
            logger.notice("main thread stalled \(seconds) s, stack unreadable")
        case let .stalled(seconds, stack):
            // The raw line comes first and needs no dyld lock. `dladdr` below takes it, so if the
            // main thread is stuck holding it, this line is all that gets out.
            let raw = stack.map { "0x" + String($0, radix: 16) }.joined(separator: " ")
            let app = "0x" + String(appBase, radix: 16)
            logger.notice("main thread stalled \(seconds) s, app at \(app, privacy: .public): \(raw, privacy: .public)")
            let frames = stack.enumerated().map { "#\($0) \(describe($1))" }
            let lines = stride(from: 0, to: frames.count, by: framesPerLine).map {
                frames[$0..<min($0 + framesPerLine, frames.count)].joined(separator: " | ")
            }
            for (index, line) in lines.enumerated() {
                logger.notice(
                    "main thread stalled \(seconds) s, stack \(index + 1)/\(lines.count): \(line, privacy: .public)"
                )
            }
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

// MARK: Reading the main thread's stack

/// Reads a thread's return addresses from another thread. Its buffer is allocated up front, because
/// the suspended thread may hold the allocator's lock, and nothing between suspend and resume may
/// allocate or take a lock.
nonisolated private final class MainThreadSampler {
    private static let maxFrames = 128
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

    private let thread: thread_act_t
    private let stackTop: UInt
    private let stackBottom: UInt
    private let frames = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)

    init(_ target: Target) {
        thread = target.thread
        stackTop = target.stackTop
        stackBottom = target.stackBottom
    }

    deinit {
        frames.deallocate()
    }

    func stack() -> [UInt] {
        Array(UnsafeBufferPointer(start: frames, count: capture()))
    }

    private func capture() -> Int {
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
        return walk(
            programCounter: UInt(state.__pc) & Self.addressMask,
            linkRegister: UInt(state.__lr) & Self.addressMask,
            framePointer: UInt(state.__fp)
        )
        #else
        return 0
        #endif
    }

    /// Follows the chain of frame records up the suspended stack. A function that makes no frame of
    /// its own, such as a system call's wrapper, keeps its caller only in the link register.
    private func walk(programCounter: UInt, linkRegister: UInt, framePointer start: UInt) -> Int {
        frames[0] = programCounter
        var count = 1
        var framePointer = start
        var record: (UInt, UInt) = (0, 0)
        while count < Self.maxFrames, framePointer & 0x7 == 0,
              framePointer >= stackBottom, framePointer < stackTop {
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
}
