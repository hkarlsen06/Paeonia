import Darwin
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// Deterministic performance measurement utilities used to prove every optimization improves
/// either main-thread CPU occupancy, wall-clock latency, or algorithmic work counts.
nonisolated enum PerfBench {
    struct Summary: Codable, Sendable {
        let name: String
        let iterations: Int
        let minMs: Double
        let medianMs: Double
        let p95Ms: Double
        let meanMs: Double
        let mainThreadCPUMs: Double?
        let detail: String
    }

    private static let outputLock = Mutex<Void>(())

    static func isRunningOnMainThread() -> Bool {
        pthread_main_np() != 0
    }

    /// Exact user+system CPU milliseconds consumed by the current thread (call on `@MainActor`
    /// before and after an operation to measure exact main-thread CPU work, independent of
    /// background threads and async suspensions).
    static func currentThreadCPUMilliseconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ints in
                thread_info(mach_thread_self(), thread_flavor_t(THREAD_BASIC_INFO), ints, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let userMs = Double(info.user_time.seconds) * 1_000.0 + Double(info.user_time.microseconds) / 1_000.0
        let sysMs = Double(info.system_time.seconds) * 1_000.0 + Double(info.system_time.microseconds) / 1_000.0
        return userMs + sysMs
    }

    @discardableResult
    static func measureSync(
        _ name: String,
        warmup: Int = 2,
        iterations: Int = 9,
        detail: String = "",
        _ body: () throws -> Void
    ) rethrows -> Summary {
        for _ in 0..<warmup { try body() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        let onMain = isRunningOnMainThread()
        let cpuBefore = onMain ? currentThreadCPUMilliseconds() : nil
        for _ in 0..<iterations {
            let start = ContinuousClock.now
            try body()
            let elapsed = durationMs(start.duration(to: .now))
            samples.append(elapsed)
        }
        let cpuAfter = onMain ? currentThreadCPUMilliseconds() : nil
        let mainCPU: Double? = if let cpuBefore, let cpuAfter {
            (cpuAfter - cpuBefore) / Double(iterations)
        } else {
            nil
        }
        let summary = summarize(name: name, samples: samples, mainThreadCPUMs: mainCPU, detail: detail)
        emit(summary)
        return summary
    }

    @MainActor
    @discardableResult
    static func measureMainActorAsync(
        _ name: String,
        warmup: Int = 1,
        iterations: Int = 7,
        detail: String = "",
        _ body: @MainActor () async throws -> Void
    ) async rethrows -> Summary {
        for _ in 0..<warmup { try await body() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        var mainCPUSamples: [Double] = []
        mainCPUSamples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let cpuBefore = currentThreadCPUMilliseconds()
            let start = ContinuousClock.now
            try await body()
            let elapsed = durationMs(start.duration(to: .now))
            let cpuDelta = currentThreadCPUMilliseconds() - cpuBefore
            samples.append(elapsed)
            mainCPUSamples.append(cpuDelta)
        }
        let sortedCPU = mainCPUSamples.sorted()
        let medianCPU = sortedCPU[sortedCPU.count / 2]
        let summary = summarize(name: name, samples: samples, mainThreadCPUMs: medianCPU, detail: detail)
        emit(summary)
        return summary
    }

    static func durationMs(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    static func deterministicUUID(_ index: Int) -> UUID {
        let hex = String(format: "00000000-0000-4000-8000-%012x", index & 0xFFFF_FFFF_FFFF)
        return UUID(uuidString: hex) ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0))
    }

    static func deterministicBytes(count: Int, seed: UInt64 = 0x5041_454F_4E49_4101) -> Data {
        var data = Data(count: count)
        var state = seed
        data.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                ptr[i] = UInt8(truncatingIfNeeded: state >> 56)
            }
        }
        return data
    }

    static func tempDirectory(_ label: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaeoniaPerfBench-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func summarize(
        name: String,
        samples: [Double],
        mainThreadCPUMs: Double?,
        detail: String
    ) -> Summary {
        let sorted = samples.sorted()
        let minVal = sorted.first ?? 0
        let medianVal = sorted[sorted.count / 2]
        let p95Index = min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))
        let p95Val = sorted[p95Index]
        let meanVal = samples.reduce(0, +) / Double(max(samples.count, 1))
        return Summary(
            name: name,
            iterations: samples.count,
            minMs: minVal,
            medianMs: medianVal,
            p95Ms: p95Val,
            meanMs: meanVal,
            mainThreadCPUMs: mainThreadCPUMs,
            detail: detail
        )
    }

    static func emitMetric(_ name: String, value: Double, detail: String = "") {
        emit(
            Summary(
                name: name,
                iterations: 1,
                minMs: value,
                medianMs: value,
                p95Ms: value,
                meanMs: value,
                mainThreadCPUMs: nil,
                detail: detail
            )
        )
    }

    static func emit(_ summary: Summary) {
        let cpuText = summary.mainThreadCPUMs.map { String(format: " mainCPU=%.3fms", $0) } ?? ""
        let extra = summary.detail.isEmpty ? "" : " | \(summary.detail)"
        let line = String(
            format: "PERF_BENCH | %@ | median=%.3fms p95=%.3fms min=%.3fms%@%@",
            summary.name, summary.medianMs, summary.p95Ms, summary.minMs, cpuText, extra
        )
        fputs(line + "\n", stdout)
        let encodedPayload: String? = (try? JSONEncoder().encode(summary)).flatMap { String(data: $0, encoding: .utf8) }
        if let encodedPayload {
            fputs("PERF_BENCH_JSON|\(encodedPayload)\n", stdout)
            Attachment.record(encodedPayload, named: "perfbench-\(summary.name).json")
        }
        fflush(stdout)
        guard let path = ProcessInfo.processInfo.environment["PAEONIA_BENCH_OUT"], !path.isEmpty,
              let encodedPayload
        else { return }
        let bytes = Data((encodedPayload + "\n").utf8)
        outputLock.withLock { _ in
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: bytes)
            } else if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: bytes)
            }
        }
    }
}
