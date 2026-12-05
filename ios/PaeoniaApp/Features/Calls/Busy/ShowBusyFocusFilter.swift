import AppIntents
import Foundation

/// "Show me as busy" in a Focus's filters. While the Focus runs, the partner sees the person as
/// busy, and when it ends, iOS runs `perform()` again with the setting nil, which shows them free.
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

    /// Optional, so a Focus that ends runs `perform()` with nil.
    @Parameter(
        title: LocalizedStringResource(
            "calls.focusFilter.parameter",
            table: "Localizable",
            comment: "Switch in Paeonia's Focus filter. On, the partner sees the person as busy while the Focus runs."
        ),
        default: true
    )
    var showsBusy: Bool?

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
        await outbox.flush(using: LiveMemberStatusGateway.make(), accountID: accountID)
        return .result()
    }
}
