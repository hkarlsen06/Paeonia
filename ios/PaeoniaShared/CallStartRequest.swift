import Foundation
import Observation
import OSLog

/// A request to call the partner that was made outside the app's screens, such as a call back from
/// the Phone app's Recents. It can be left before any screen exists, and `CallOverlayHost` takes it
/// once the app is open, unlocked and paired, then starts the call through `CallStarter`. The call
/// engine stays in the app, so an intent that the widget extension compiles can leave a request too.
nonisolated struct CallStartRequest: Equatable, Identifiable, Sendable {
    /// Every source is the person's own tap or request, so each may answer the partner's ringing call,
    /// rejoin a call or move one to this device. A source that is not must not reach `CallStarter`.
    nonisolated enum Source: Equatable, Sendable, CustomStringConvertible {
        /// The person's tap on one of Paeonia's own entry points outside the app.
        case paeonia
        /// Now under the partner's ask to talk, or Call under a planned call's reminder. The two
        /// already agreed to talk, so the busy and night questions stay down.
        case agreed
        /// A Home Screen quick action on Paeonia's app icon.
        case quickAction
        /// A Siri or Shortcuts App Shortcut for calling the partner.
        case appShortcut
        /// A call from Recents, a contact card or Siri. Either identifier can be missing.
        case recents(handle: String?, contactID: String?)

        /// The call log is public. Keep names, addresses and contact identifiers out of it.
        var description: String {
            switch self {
            case .paeonia: "paeonia"
            case .agreed: "agreed"
            case .quickAction: "quickAction"
            case .appShortcut: "appShortcut"
            case .recents: "recents"
            }
        }
    }

    /// Whom a saved way to call was made for. A shortcut or an alert can outlast a relationship.
    nonisolated enum Callee: Equatable, Sendable {
        case couple(UUID)
        /// A shortcut from the Shortcuts app names the partner's account.
        case partner(UUID)
    }

    /// How long a taken request may still start its call.
    static let lifetime: TimeInterval = 30
    /// How long a request lasts from when it was made, taken or not, so none waits forever.
    static let hardLifetime: TimeInterval = 60

    let id: UUID
    let createdAt: Date
    let video: Bool
    let source: Source
    /// Nil for one that names nobody, such as a control, which calls whoever is the partner now.
    let callee: Callee?
    /// After this the request starts nothing. Nil while it waits for the app to be open, unlocked
    /// and paired, so a cold launch or the app lock does not use the 30 seconds up.
    private(set) var deadline: Date?

    init(id: UUID = UUID(), video: Bool, source: Source, callee: Callee? = nil, createdAt: Date = .now) {
        self.id = id
        self.createdAt = createdAt
        self.video = video
        self.source = source
        self.callee = callee
    }

    /// False once the person has another partner than the one the request was made for.
    func isFor(coupleID: UUID?, partnerID: UUID?) -> Bool {
        switch callee {
        case let .couple(id): id == coupleID
        case let .partner(id): id == partnerID
        case nil: true
        }
    }

    /// The request with its deadline set, or nil when it waited past its hard lifetime.
    fileprivate func taken(at date: Date) -> CallStartRequest? {
        let expiry = createdAt + Self.hardLifetime
        guard date < expiry else { return nil }
        var request = self
        request.deadline = min(date + Self.lifetime, expiry)
        return request
    }
}

/// Holds the one start request that waits for the app. It lives in memory only, so a request never
/// outlives the run of the app it was made in.
@MainActor
@Observable
final class CallStartRequests {
    static let shared = CallStartRequests()
    /// Each step of a start from outside the app's screens, at `.notice` so a phone keeps the
    /// lines: `log show --predicate 'subsystem == "no.paeonia.app" AND category == "CallStart"'`.
    nonisolated static let log = Logger(subsystem: "no.paeonia.app", category: "CallStart")

    /// A newer request replaces the one that waits.
    private(set) var waiting: CallStartRequest?

    func leave(_ request: CallStartRequest) {
        let source = String(describing: request.source)
        Self.log.notice("start request left: source=\(source, privacy: .public), video=\(request.video)")
        waiting = request
    }

    /// Hands over the waiting request with its deadline set. Nil when none waits, or when it
    /// waited too long, which drops it.
    func take(now: Date = .now) -> CallStartRequest? {
        guard let request = waiting else { return nil }
        waiting = nil
        guard let taken = request.taken(at: now) else {
            Self.log.notice("start request dropped: it waited more than \(Int(CallStartRequest.hardLifetime)) s")
            return nil
        }
        return taken
    }

    /// Forgets the waiting request, such as when the app shows sign-in, pairing or the paywall, or
    /// goes to the background, so a call never rings later by surprise. `reason` is for the log.
    func drop(because reason: String) {
        guard waiting != nil else { return }
        Self.log.notice("start request dropped: \(reason, privacy: .public)")
        waiting = nil
    }
}
