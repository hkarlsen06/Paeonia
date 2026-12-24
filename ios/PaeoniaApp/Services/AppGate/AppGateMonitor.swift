import CryptoKit
import Foundation
import Observation

/// Asks the relay whether the app is open, so the operator's switches work while Convex is down.
/// A failed request keeps the last answer: being offline never locks anyone out. So does an answer
/// without a status the operator signed (`SignedAppStatus`), or with one older than this phone has
/// obeyed before.
@MainActor
@Observable
final class AppGateMonitor {
    static let shared = AppGateMonitor()

    static let openInterval: Duration = .seconds(300)
    /// Short, so lifting a switch frees the app quickly.
    static let gatedInterval: Duration = .seconds(30)

    private(set) var gate = AppGate.open

    /// The newest signed status since launch. The gate follows it as time passes, because a maintenance
    /// notice ends by itself.
    private var signed: SignedAppStatus?
    /// When the newest status this phone ever obeyed was signed, kept across launches.
    private static let newestIssuedAtKey = "appGate.newestStatusIssuedAt"
    private let defaults: UserDefaults
    private let keys: [Curve25519.Signing.PublicKey]
    /// The body of the relay's answer, or nil when the request failed.
    private let answer: @MainActor () async -> Data?
    private var polling: Task<Void, Never>?
    private var lastCheckedAt: ContinuousClock.Instant?

    init(
        defaults: UserDefaults = .standard,
        keys: [Curve25519.Signing.PublicKey] = SignedAppStatus.operatorKeys,
        answer: (@MainActor () async -> Data?)? = nil
    ) {
        self.defaults = defaults
        self.keys = keys
        self.answer = answer ?? Self.relayAnswer()
    }

    private static func relayAnswer() -> @MainActor () async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        let url = PaeoniaRelay.baseURL.appending(path: "status")
        return {
            guard let (data, response) = try? await session.data(from: url),
                (response as? HTTPURLResponse)?.statusCode == 200
            else { return nil }
            return data
        }
    }

    /// Checks now (unless open and checked within `openInterval`) and keeps checking until `stop()`.
    func start() {
        stop()
        polling = Task { [weak self] in
            while !Task.isCancelled, let self {
                if gate == .open, let lastCheckedAt {
                    let elapsed = lastCheckedAt.duration(to: .now)
                    let remaining = Self.openInterval - elapsed
                    if remaining > .zero {
                        try? await Task.sleep(for: remaining)
                        guard !Task.isCancelled else { return }
                    }
                }
                await refresh()
                try? await Task.sleep(for: gate == .open ? Self.openInterval : Self.gatedInterval)
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    func refresh(now: Date = .now) async {
        if let data = await answer() {
            lastCheckedAt = .now
            let newestSeen = (defaults.object(forKey: Self.newestIssuedAtKey) as? TimeInterval)
                .map(Date.init(timeIntervalSince1970:))
            if let status = SignedAppStatus(response: data, keys: keys),
                status.supersedes(newestSeen: newestSeen, now: now)
            {
                signed = status
                defaults.set(status.issuedAt.timeIntervalSince1970, forKey: Self.newestIssuedAtKey)
            }
        }
        let status = signed?.status(at: now) ?? AppStatus(minimumBuild: nil, maintenance: nil)
        gate = AppGate(status: status, build: .current, prefersNorwegian: AppGate.prefersNorwegian)
    }
}
