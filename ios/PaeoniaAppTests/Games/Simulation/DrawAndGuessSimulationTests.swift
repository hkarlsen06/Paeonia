import Foundation
import Testing
@testable import PaeoniaApp

/// Two phones play Draw & Guess against the in-memory server with faults, and
/// the invariants in `SimDriver` are checked whenever the network is up and the
/// queues have drained. A failure prints its seed and the action log.
///
/// Run more seeds locally with `TEST_RUNNER_DNG_SIM_SEEDS=500` (xcodebuild passes
/// `TEST_RUNNER_` variables to the test process without the prefix), start
/// elsewhere with `TEST_RUNNER_DNG_SIM_FIRST_SEED`, and replay one seed with
/// `TEST_RUNNER_DNG_SIM_SEED`. `TEST_RUNNER_DNG_SIM_STEPS` sets the steps per seed, and
/// `TEST_RUNNER_DNG_SIM_FAULT_SCALE` multiplies the network fault rates, and
/// `TEST_RUNNER_DNG_SIM_CHAOS_PERCENT` sets how many steps the world acts in.
///
/// A seed plays the same game on every run of the same code and steps, alone or after other
/// seeds, so `TEST_RUNNER_DNG_SIM_DUMP=1` with a failing seed shows how it got there.
@MainActor
@Suite(.serialized)
struct DrawAndGuessSimulationTests {
    /// Seeds in the default run. They play one after another, because phones of two seeds
    /// that run side by side wake each other and change the order things happen in.
    static let defaultSeedCount = 4

    private static func environmentNumber(_ name: String) -> UInt64? {
        ProcessInfo.processInfo.environment[name].flatMap(UInt64.init)
    }

    @Test func twoPhonesPlayManySeededGames() async {
        let seeds: [UInt64]
        if let only = Self.environmentNumber("DNG_SIM_SEED") {
            seeds = [only]
        } else {
            let first = Self.environmentNumber("DNG_SIM_FIRST_SEED") ?? 1
            let count = Self.environmentNumber("DNG_SIM_SEEDS") ?? UInt64(Self.defaultSeedCount)
            seeds = Array(first..<(first + count))
        }
        #expect(SimSerialExecutor.install(), "No enqueue hook in this Swift runtime, so a seed does not replay.")
        defer { SimSerialExecutor.remove() }
        let failures = await SimReport.play(seeds, atOnce: 1) { await Self.play(seed: $0) }
        SimReport.write("ran \(seeds.count) seeds, \(failures) failed")
    }

    /// Seed 4 once gave three different logs in three runs, from step 10 on.
    @Test func aSeedPlaysTheSameGameAgain() async throws {
        try #require(SimSerialExecutor.install())
        defer { SimSerialExecutor.remove() }
        var logs: [[String]] = []
        for _ in 0..<2 {
            let driver = SimDriver(seed: 4, config: SimDriver.Config(steps: 60, isReplayable: true))
            try await SimReport.run(timeout: .seconds(60)) { try await driver.run() }
            logs.append(driver.log.lines + [await driver.ledgerDump()])
        }
        let split = zip(logs[0], logs[1]).first { $0 != $1 }
        #expect(logs[0] == logs[1], "First difference: \(split.map { "\($0.0) / \($0.1)" } ?? "the length")")
    }

    /// Plays one seed and returns whether it passed.
    private static func play(seed: UInt64) async -> Bool {
        var config = SimDriver.Config(isReplayable: true)
        if let steps = environmentNumber("DNG_SIM_STEPS") {
            config.steps = Int(steps)
        }
        if let faults = ProcessInfo.processInfo.environment["DNG_SIM_FAULT_SCALE"].flatMap(Double.init) {
            config.faultScale = faults
        }
        if let chaos = environmentNumber("DNG_SIM_CHAOS_PERCENT") {
            config.chaosRate = Double(chaos) / 100
        }
        let driver = SimDriver(seed: seed, config: config)
        do {
            try await SimReport.run(timeout: .seconds(Double(config.steps) * 0.6)) { try await driver.run() }
            SimReport.write(await driver.summary())
            if ProcessInfo.processInfo.environment["DNG_SIM_DUMP"] != nil {
                SimReport.write(driver.log.tail(100_000))
            }
            return true
        } catch {
            SimReport.write("FAILED seed \(seed): \(error)\n\(driver.log.tail())\n\(await driver.ledgerDump())")
            Issue.record("""
            Draw & Guess simulation failed with seed \(seed): \(error)
            Replay with TEST_RUNNER_DNG_SIM_SEED=\(seed). Log:
            \(driver.log.tail())
            """)
            return false
        }
    }
}
