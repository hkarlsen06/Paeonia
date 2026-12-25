import Foundation
@testable import PaeoniaApp

// Waiting for the phones to go quiet, and bringing the network back so every queue can drain.
extension CorpseSimDriver {
    var serverVersion: Int { server.viewVersion }

    func letTasksRun() async {
        try? await Task.sleep(for: .milliseconds(2))
    }

    func settleAndCheck() async throws {
        log.add("settle")
        settleCount += 1
        await settle()
        try await checkSettled()
    }
}
