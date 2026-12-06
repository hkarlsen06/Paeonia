import Foundation
import Observation

/// Asks the relay whether the app is open, so the operator's switches work while Convex is down.
/// A failed request keeps the last answer: being offline never locks anyone out.
@MainActor
@Observable
final class AppGateMonitor {
    static let shared = AppGateMonitor()

    static let openInterval: Duration = .seconds(300)
    /// Short, so lifting a switch frees the app quickly.
    static let gatedInterval: Duration = .seconds(30)

    private(set) var gate = AppGate.open

    private let session: URLSession
    private let url = PaeoniaRelay.baseURL.appending(path: "status")
    private var polling: Task<Void, Never>?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
    }

    /// Checks now and keeps checking until `stop()`. Calling it again restarts the loop with a fresh check.
    func start() {
        stop()
        polling = Task { [weak self] in
            while !Task.isCancelled, let self {
                await refresh()
                try? await Task.sleep(for: gate == .open ? Self.openInterval : Self.gatedInterval)
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    private func refresh() async {
        guard let (data, response) = try? await session.data(from: url),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let status = try? JSONDecoder().decode(AppStatus.self, from: data)
        else { return }
        gate = AppGate(status: status, build: .current, prefersNorwegian: AppGate.prefersNorwegian)
    }
}
