import Combine
@preconcurrency import ConvexMobile
import ClerkKit
import Foundation
import Observation
import UIKit

/// Where the live socket stands. Safe to show as a subtle "connecting" hint.
nonisolated enum LiveConnectionState: Equatable, Sendable {
    /// No client yet: nothing has subscribed, or the build has no Convex URL or Clerk key.
    case idle
    case connecting
    case connected
}

/// Delay between failed cache logins: 1 s, doubling to a 30 s cap, back to 1 s after a success.
nonisolated struct LiveLoginBackoff: Sendable {
    private(set) var delay: Duration = .seconds(1)

    mutating func nextDelay() -> Duration {
        defer { delay = min(delay * 2, .seconds(30)) }
        return delay
    }

    mutating func reset() {
        delay = .seconds(1)
    }
}

/// Owns the one `ConvexClientWithAuth` used for live subscriptions.
///
/// The client is created on first use, after `PaeoniaClerk.configureIfPossible()`
/// ran, and follows the Clerk session through `PaeoniaConvexAuthProvider`.
/// Never call `logout()` on it. The provider's `logout()` signs out of Clerk.
/// Sign out through Clerk and the client follows.
/// Writes and one-shot reads keep using `PaeoniaConvexClient`.
@Observable
final class LiveConvexConnection {
    static let shared = LiveConvexConnection()

    private(set) var connectionState: LiveConnectionState = .idle
    private(set) var isAuthenticated = false
    /// Which subscriptions may be open while the app opens.
    @ObservationIgnored let opening = LiveOpening(demand: .shared)

    @ObservationIgnored private var client: ConvexClientWithAuth<String>?
    /// The Clerk user the client last logged in as. The auth provider's logout
    /// signs out of Clerk a second time and skips clearing the socket's token
    /// when that call fails, so the client can stay logged in as the previous
    /// person after an account switch.
    @ObservationIgnored private var authenticatedAccountID: String?
    /// Sinks, not `.values`. The socket reports connecting and connected a few
    /// milliseconds apart, and `.values` asks for one state at a time, so the
    /// subject dropped the later state and every live query ended at once.
    @ObservationIgnored private var observers: [AnyCancellable] = []
    @ObservationIgnored private var activeLoginTask: Task<Void, Never>?
    // Shared by every waiting feed, so seven subscriptions make one login attempt per delay.
    @ObservationIgnored private var loginBackoff = LiveLoginBackoff()
    @ObservationIgnored private var nextLoginAttemptAt: ContinuousClock.Instant?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var sleepWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    /// Resets login backoff and wakes waiting feeds right away when the network returns.
    func wakeOnReconnect() {
        loginBackoff.reset()
        nextLoginAttemptAt = nil
        let waiters = Array(sleepWaiters.values)
        sleepWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Returns the client once Convex accepts the Clerk session, or `nil` when
    /// live data is not configured or the task is cancelled. Waits while signed out.
    func authenticatedClient() async -> ConvexClientWithAuth<String>? {
        guard let client = makeClientIfNeeded() else {
            return nil
        }

        while !Task.isCancelled {
            let accountID = PaeoniaClerk.currentAccountID()
            if Self.isLoggedIn(
                as: accountID,
                isAuthenticated: isAuthenticated,
                authenticatedAccountID: authenticatedAccountID
            ) {
                return client
            }
            // The provider logs in on Clerk session changes. This covers a cold
            // launch where a stored session exists and no change event follows,
            // and a socket still logged in as the previous account.
            if let inFlight = activeLoginTask {
                // Coalesce concurrent feed startups onto the single in-flight login instead of
                // making 17 waiting feeds sleep 500 ms.
                await inFlight.value
                continue
            }
            let loginAllowed = nextLoginAttemptAt.map { ContinuousClock.now >= $0 } ?? true
            if loginAllowed, accountID != nil, Clerk.shared.isLoaded {
                let task = Task { [weak self] in
                    let result = await client.loginFromCache()
                    guard let self else { return }
                    if case .failure = result {
                        // Offline or the token service is down. Wait instead of retrying at once.
                        self.nextLoginAttemptAt = ContinuousClock.now + self.loginBackoff.nextDelay()
                    } else {
                        self.loginBackoff.reset()
                        self.nextLoginAttemptAt = nil
                        self.authenticatedAccountID = accountID
                        self.isAuthenticated = true
                    }
                    self.activeLoginTask = nil
                }
                activeLoginTask = task
                await task.value
                continue
            }
            await sleepOrWake(for: Self.wait(untilNextLoginAt: nextLoginAttemptAt, now: .now))
        }
        return nil
    }

    private func sleepOrWake(for duration: Duration) async {
        let id = UUID()
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            self?.resumeWaiter(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                sleepWaiters[id] = continuation
            }
        } onCancel: {
            timer.cancel()
            Task { @MainActor [weak self] in
                self?.resumeWaiter(id)
            }
        }
        timer.cancel()
    }

    private func resumeWaiter(_ id: UUID) {
        sleepWaiters.removeValue(forKey: id)?.resume()
    }

    /// How long a waiting feed sleeps before it checks again. During a failed-login
    /// backoff (offline, up to 30 seconds) nothing can change before the next
    /// attempt, so every feed sleeps until then instead of waking twice a second.
    nonisolated static func wait(
        untilNextLoginAt nextLoginAttemptAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant
    ) -> Duration {
        let poll = Duration.milliseconds(500)
        guard let nextLoginAttemptAt else {
            return poll
        }
        return max(nextLoginAttemptAt - now, poll)
    }

    /// Subscriptions may only use the socket when it is logged in as the person
    /// signed in to Clerk right now. Otherwise results for one account would be
    /// stored under another.
    nonisolated static func isLoggedIn(
        as accountID: String?,
        isAuthenticated: Bool,
        authenticatedAccountID: String?
    ) -> Bool {
        isAuthenticated && accountID != nil && authenticatedAccountID == accountID
    }

    private func makeClientIfNeeded() -> ConvexClientWithAuth<String>? {
        if let client {
            return client
        }
        guard PaeoniaClerk.configureIfPossible(bundle: bundle),
              let url = try? PaeoniaConvexClientProvider.deploymentURL(in: bundle)
        else {
            return nil
        }

        let authProvider = PaeoniaConvexAuthProvider()
        let client = ConvexClientWithAuth(
            deploymentUrl: url.absoluteString,
            authProvider: authProvider as any ConvexMobile.AuthProvider<String>
        )
        authProvider.bind(client: client)
        self.client = client
        connectionState = .connecting
        if reconnectTask == nil {
            reconnectTask = Task { @MainActor [weak self] in
                for await _ in NetworkReconnectSignal.shared.reconnects() {
                    guard !Task.isCancelled else { return }
                    self?.wakeOnReconnect()
                }
            }
        }
        observe(client)
        return client
    }

    private func observe(_ client: ConvexClientWithAuth<String>) {
        if UIApplication.shared.applicationState == .active {
            opening.becameActive()
        }
        observers = [
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [opening] _ in opening.becameActive() },
            NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
                .sink { [opening] _ in opening.enteredBackground() },
            client.watchWebSocketState()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    self?.connectionState = state == .connected ? .connected : .connecting
                    self?.opening.connectionChanged(isConnected: state == .connected)
                },
            client.authState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    if case .authenticated = state {
                        self?.authenticatedAccountID = PaeoniaClerk.currentAccountID()
                        self?.isAuthenticated = true
                    } else {
                        self?.authenticatedAccountID = nil
                        self?.isAuthenticated = false
                    }
                },
        ]
    }
}
