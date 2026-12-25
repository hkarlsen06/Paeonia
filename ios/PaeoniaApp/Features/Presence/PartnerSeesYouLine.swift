import Foundation
import Observation

/// Tells this person, once per phone, that the partner sees them too: "Robin also sees when you're
/// here", beside the partner's avatar on Us. A tap opens "Show when I'm here". It waits for a visit to
/// Us with nothing in its way, and is used up the moment it shows.
@MainActor
final class PartnerSeesYouLine {
    /// Us, as far as the line goes.
    nonisolated enum Visit: Equatable, Sendable {
        /// The person is on another tab or outside the app.
        case away
        /// Us is still coming in.
        case arriving
        /// Something is over Us. The line then waits for a later visit, so it never comes right after
        /// the pairing celebration, the first day or a letter.
        case covered
        case clear
    }

    private let presence: PartnerPresenceModel
    private let pause: Duration
    private var wasCovered = false
    private var task: Task<Void, Never>?

    init(presence: PartnerPresenceModel, pause: Duration = .seconds(3)) {
        self.presence = presence
        self.pause = pause
    }

    /// Follows the visit. `isCovered` looks for what `visit` can't say, just before the line shows.
    func follow(_ visit: Visit, isCovered: @escaping () -> Bool) {
        task?.cancel()
        switch visit {
        case .away: wasCovered = false
        case .arriving: break
        case .covered: wasCovered = true
        case .clear:
            guard !wasCovered, let mark = presence.partnerSeesYouMark, !mark.isSet() else { return }
            task = Task { await show(mark, isCovered: isCovered) }
        }
    }

    private func show(_ mark: PartnerSeesYouMark, isCovered: () -> Bool) async {
        // The setting is known only once this phone hears from the server.
        for await isTrue in Observations({ [presence] in presence.partnerSeesThisPerson }) where isTrue { break }
        try? await Task.sleep(for: pause)
        guard !Task.isCancelled, !isCovered(), presence.tellPartnerSeesYou() else { return }
        mark.set()
    }
}

/// Whether this phone has shown the line. Nothing clears it: not a sign-out, another account, a purge
/// or a new partner. A backup brings it along to a new phone.
struct PartnerSeesYouMark {
    let isSet: () -> Bool
    let set: () -> Void

    static func stored(in defaults: UserDefaults = .standard) -> Self {
        let key = "paeonia.presence.partnerSeesYouShown.v1"
        return Self(isSet: { defaults.bool(forKey: key) }, set: { defaults.set(true, forKey: key) })
    }
}
