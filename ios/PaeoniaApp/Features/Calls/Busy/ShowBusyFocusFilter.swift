import AppIntents
import Foundation

/// "Show me as busy" in a Focus's filters. While the Focus runs, the partner sees the person as
/// busy, and when it ends, iOS runs `perform()` again with the parameter's default, which shows them
/// free. iOS also runs it with the default when its Focus service starts, as after a restart, for people
/// who never set it up too.
/// It needs no permission and says only what the person picked. It runs in the background with
/// little time, so it saves the change before it sends it (`TalkStatusOutbox`).
struct ShowBusyFocusFilter: SetFocusFilterIntent {
    static let title = LocalizedStringResource(
        "calls.focusFilter.title",
        table: "Localizable",
        comment: "Name of Paeonia's Focus filter that shows the person as busy to their partner."
    )
    static let description: IntentDescription? = IntentDescription(LocalizedStringResource(
        "calls.focusFilter.description",
        table: "Localizable",
        comment: "Description of Paeonia's Focus filter."
    ))

    /// Never give it a default. A Focus that ended would show the person as busy for 12 more hours.
    @Parameter(
        title: LocalizedStringResource(
            "calls.focusFilter.parameter",
            table: "Localizable",
            comment: "Switch in Paeonia's Focus filter. On, the partner sees the person as busy while the Focus runs."
        )
    )
    var showsBusy: Bool?

    /// Adding the filter offers it switched on.
    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) -> [Self] {
        let filter = Self()
        filter.showsBusy = true
        return [filter]
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: Self.title)
    }

    /// Cap a Focus-driven busy state at 12 hours so a missed Focus-off callback never leaves the
    /// person stuck showing as busy forever.
    private static let focusMaxDuration: TimeInterval = 12 * 3_600

    /// Saves the change for the signed-in account before it sends it, so it is never sent for
    /// someone who signs in later. Signed out, it saves nothing.
    func perform() async throws -> some IntentResult {
        let now = Date.now
        let isBusy = showsBusy == true
        let change = TalkStatusChange(
            busy: isBusy, until: isBusy ? now.addingTimeInterval(Self.focusMaxDuration) : nil,
            source: .focus, setAt: now)
        guard let accountID = await PaeoniaClerk.loadedAccountID(timeout: .seconds(5)) else { return .result() }
        let outbox = TalkStatusOutbox.appGroup
        outbox.save(change, for: accountID)
        UserDefaults.standard.set(isBusy, forKey: Self.saidBusyKey)
        await outbox.flush(using: LiveMemberStatusGateway.make(), accountID: accountID)
        return .result()
    }

    /// Whether the last `perform()` on this phone said busy. Nothing before 1.2.0.
    private static let saidBusyKey = "talk-status.focus-said-busy"

    /// iOS can't run the filter while Paeonia is closed, so the app asks as it opens what a Focus says now, and
    /// saves it if this phone last said something else. A busy the person set by hand stays
    /// (`StoredTalkStatus.keepsStatus`).
    static func catchUp() async {
        let filter = (try? await current) ?? Self()
        let isBusy = filter.showsBusy == true
        guard missed(isBusy: isBusy, lastSaid: UserDefaults.standard.object(forKey: saidBusyKey) as? Bool) else {
            UserDefaults.standard.set(isBusy, forKey: saidBusyKey)
            return
        }
        _ = try? await filter.perform()
    }

    /// The first time, only "free" is saved. The default was busy before 1.2.0, so a restart showed people as
    /// busy for 12 hours. A busy may be one the person has turned off since the Focus began.
    nonisolated static func missed(isBusy: Bool, lastSaid: Bool?) -> Bool {
        guard let lastSaid else { return !isBusy }
        return lastSaid != isBusy
    }
}
