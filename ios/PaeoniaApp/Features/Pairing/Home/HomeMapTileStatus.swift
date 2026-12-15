import Foundation
import Observation
import OSLog

/// Reachability of Home's map endpoints. Rendering delays do not establish an outage.
nonisolated enum HomeMapTiles: Equatable, Sendable {
    case trying
    case available
    /// The map stays visible while the phone has no connection.
    case offline
    /// An endpoint check failed. The map card, or Apple Maps on a wide iPad, stays until a check succeeds.
    case unavailable(retryAfter: Date)
}

@Observable
final class HomeMapTileStatus {
    private(set) var tiles: HomeMapTiles = .trying
    /// MapLibre has finished drawing the map at least once, from the network or from tiles
    /// saved on the phone. `tiles` says only whether the endpoints answer.
    private(set) var hasDrawn = false
    let styleURL: URL
    @ObservationIgnored private let check: (URL) async throws -> Void
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private var loadRevision = 0

    static let loadTimeout: Duration = .seconds(10)
    private static let retryDelay: TimeInterval = 60
    nonisolated static let logger = Logger(subsystem: "no.paeonia.app", category: "HomeMap")

    init(
        styleURL: URL = HomeMapLibreView.styleURL,
        check: @escaping (URL) async throws -> Void = { try await HomeMapTileStatus.fetchStyle($0) }
    ) {
        self.styleURL = styleURL
        self.check = check
    }

    var showsMapHeader: Bool {
        if case .unavailable = tiles { false } else { true }
    }

    /// The map card, or Apple Maps on a wide iPad, stands in for the map header only when
    /// OpenFreeMap can't draw a map that is due. Without both places, the header shows the
    /// world faintly instead, and that preview stays hidden until OpenFreeMap answers again.
    func showsMapHeader(for state: CoupleMapState) -> Bool {
        switch state {
        case .loading, .ready: showsMapHeader
        default: true
        }
    }

    func mapLoaded() {
        loadRevision += 1
        Self.logger.notice("Map finished loading")
        hasDrawn = true
        update(.available)
    }

    /// A render delay or delegate error prompts a separate reachability check.
    func mapDidNotLoad() async {
        guard showsMapHeader else { return }
        await checkTiles()
    }

    func checkIfDue() async {
        switch tiles {
        case .offline:
            await checkTiles()
        case let .unavailable(retryAfter) where retryAfter <= .now:
            await checkTiles()
        default:
            break
        }
    }

    /// Returning to the app can recover immediately, without waiting for the retry date.
    func checkOnReturn() async {
        switch tiles {
        case .offline, .unavailable:
            await checkTiles()
        case .trying, .available:
            break
        }
    }

    func watch() async {
        await checkIfDue()
        while let delay = nextCheck {
            do {
                try await Self.sleepOrReconnect(for: delay)
            } catch {
                return
            }
            await checkTiles()
        }
    }

    private nonisolated static func sleepOrReconnect(for delay: Duration) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Task.sleep(for: delay)
            }
            group.addTask {
                for await _ in NetworkReconnectSignal.shared.reconnects() {
                    return
                }
                try await Task.sleep(for: .seconds(86_400))
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private var nextCheck: Duration? {
        switch tiles {
        case .trying, .available:
            return nil
        case .offline:
            return .seconds(30)
        case let .unavailable(retryAfter):
            return .seconds(max(1, retryAfter.timeIntervalSinceNow))
        }
    }

    private func checkTiles() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let revision = loadRevision
        let failure: PaeoniaFailure?
        do {
            try await check(styleURL)
            failure = nil
            Self.logger.notice("Map endpoint check succeeded")
        } catch is CancellationError {
            Self.logger.debug("Map endpoint check cancelled")
            return
        } catch let error as URLError where error.code == .cancelled {
            Self.logger.debug("Map endpoint request cancelled")
            return
        } catch {
            let underlying = error as NSError
            Self.logger.error("""
                Map endpoint check failed: domain=\(underlying.domain, privacy: .public) \
                code=\(underlying.code) detail=\(underlying.localizedDescription, privacy: .private)
                """)
            // Transient timeouts and DNS/connect blips in a tunnel are flaky-network conditions,
            // not a server outage, so keep the map header mounted instead of collapsing Home.
            failure = Self.isTransientNetworkError(error) ? .offline : PaeoniaFailure(error)
        }
        // A completed map takes precedence over an older probe.
        guard loadRevision == revision, !Task.isCancelled else { return }
        applyProbeResult(failure)
    }

    private func applyProbeResult(_ failure: PaeoniaFailure?) {
        switch failure {
        case nil:
            update(.available)
        case .offline:
            if case .unavailable = tiles {
                update(.unavailable(retryAfter: .now.addingTimeInterval(Self.retryDelay)))
            } else {
                update(.offline)
            }
        case .other:
            update(.unavailable(retryAfter: .now.addingTimeInterval(Self.retryDelay)))
        }
    }

    private nonisolated static func isTransientNetworkError(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return true
            default:
                return false
            }
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error {
            return isTransientNetworkError(underlying)
        }
        return false
    }

    private func update(_ next: HomeMapTiles) {
        guard tiles != next else { return }
        Self.logger.notice("""
            Map reachability changed: \(String(describing: self.tiles), privacy: .public) \
            to \(String(describing: next), privacy: .public)
            """)
        tiles = next
    }
}

extension HomeMapTileStatus {
    /// Checks a world tile too. The style and its source description can work while
    /// OpenFreeMap's tile server is down.
    nonisolated static func fetchStyle(_ url: URL, session: URLSession = .paeonia) async throws {
        let style = try await JSONDecoder().decode(Style.self, from: fetch(url, stage: "style", session: session))
        for source in style.sources.values where source.type == "vector" {
            guard let sourceURL = source.url else { throw URLError(.badServerResponse) }
            let tileJSON = try await JSONDecoder().decode(
                TileJSON.self, from: fetch(sourceURL, stage: "source", session: session)
            )
            guard let template = tileJSON.tiles.first,
                  let tileURL = URL(string: template
                    .replacingOccurrences(of: "{z}", with: "0")
                    .replacingOccurrences(of: "{x}", with: "0")
                    .replacingOccurrences(of: "{y}", with: "0")) else {
                throw URLError(.badServerResponse)
            }
            _ = try await fetch(tileURL, stage: "world tile", session: session)
        }
    }

    private nonisolated static func fetch(
        _ url: URL, stage: String, session: URLSession
    ) async throws -> Data {
        // A cached answer would hide an outage.
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        logger.notice("Checking map endpoint: \(stage, privacy: .public)")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        logger.notice("Endpoint check: \(stage, privacy: .public), HTTP \(status)")
        guard (200..<300).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private nonisolated struct Style: Decodable {
        let sources: [String: Source]

        struct Source: Decodable {
            let type: String
            let url: URL?
        }
    }

    private nonisolated struct TileJSON: Decodable {
        let tiles: [String]
    }
}
