import Foundation
import Observation

/// A request to show an in-app banner for a notification that arrived while
/// the app was open, in place of the suppressed system banner.
nonisolated struct PaeoniaForegroundNotice: Equatable, Identifiable, Sendable {
    let id = UUID()
    var title: String?
    var message: String
    let deepLink: PaeoniaDeepLink?
    /// It is about the partner, so it shows their picture.
    let showsPartnerAvatar: Bool
    /// The partner did it, such as sending a letter, so it can show in their avatar. A reminder about
    /// the partner's birthday shows their picture but is not their doing.
    var isPartnersDoing = false
    /// What it tells about, when a live feed can tell the same.
    var events: Set<PartnerEvent> = []

    /// The server holds no readable name, so a partner's push says "your partner" or "partneren
    /// din". The open app puts what this person calls them in its own banner and avatar. The Lock
    /// Screen keeps the server's words unless the person turned the name on (`PartnerNameNotifications`).
    func naming(partner name: String?) -> PaeoniaForegroundNotice {
        guard let name = name?.trimmedNonEmpty else { return self }
        var named = self
        named.title = title.map { NotificationPartnerName.naming($0, with: name) }
        named.message = NotificationPartnerName.naming(message, with: name)
        return named
    }
}

/// Bridges a tapped notification (handled in the UIKit app delegate) to the
/// SwiftUI deep-link state. The delegate cannot reach the app's `@State`
/// directly, so it routes through this shared, observable relay. It also relays
/// a foreground notice so a partner's update shows as an in-app banner instead
/// of the system notification while the app is open.
@Observable
final class PaeoniaNotificationRouter {
    static let shared = PaeoniaNotificationRouter()

    private(set) var pendingDeepLink: PaeoniaDeepLink?
    private(set) var pendingForegroundNotice: PaeoniaForegroundNotice?
    /// What the paired app has in front of the person. `MainTabView` sets it.
    @ObservationIgnored
    var screen = ForegroundScreen.elsewhere
    /// What the Questions tab has scrolled into view. `DailyChallengeScreen` sets it as the list moves,
    /// apart from `screen`, so scrolling never redraws the tabs.
    @ObservationIgnored
    var questionsInView: Set<QuestionsTabPart> = []
    /// What a notice or the screen in front already told, from the live feed or from the push.
    @ObservationIgnored
    private var told: Set<PartnerEvent> = []
    /// What this person calls their partner, while the app may show it. `RootView` sets it, and
    /// every notice carries it in place of "your partner".
    @ObservationIgnored
    var partnerName: String?
    /// Takes a notice from the partner before it becomes a banner, and says whether it did. The
    /// paired app's partner avatar sets it while it is mounted. The owner lets one that goes away
    /// remove only its own, not one that mounted after it.
    @ObservationIgnored
    private var partnerNoticeTaker: (owner: ObjectIdentifier, take: (PaeoniaForegroundNotice) -> Bool)?

    /// The notices that wait for the one before them to be read.
    @ObservationIgnored
    private var waiting: [(events: Set<PartnerEvent>, show: () -> Bool)] = []
    @ObservationIgnored
    private var pace: Task<Void, Never>?
    @ObservationIgnored
    private let spacing: Duration

    init(spacing: Duration = .seconds(4)) {
        self.spacing = spacing
    }

    func route(_ deepLink: PaeoniaDeepLink) {
        // Here too, because the root sees no change when the same link comes again.
        UnsavedForms.shared.linkCame()
        pendingDeepLink = deepLink
    }

    func consumePendingDeepLink() {
        pendingDeepLink = nil
    }

    /// Shows `notice` in the partner's picture or as a banner, unless the screen in front already
    /// shows where it leads, or another notice told the same.
    func presentForegroundNotice(_ notice: PaeoniaForegroundNotice) {
        tellOnce(notice.events) { [weak self] in
            guard let self, notice.deepLink.map(isInView) != true else { return false }
            let notice = notice.naming(partner: partnerName)
            if notice.isPartnersDoing, partnerNoticeTaker?.take(notice) == true { return true }
            pendingForegroundNotice = notice
            return true
        }
    }

    /// Runs `show` for `events` unless all of them were told before. Two that come close together both
    /// get time to be read, so the later one waits. `show` says whether it showed anything.
    func tellOnce(_ events: Set<PartnerEvent>, show: @escaping () -> Bool) {
        if !events.isEmpty, events.isSubset(of: told) { return }
        markTold(events)
        waiting.append((events, show))
        if pace == nil { showNext() }
    }

    private func showNext() {
        pace = nil
        while !waiting.isEmpty {
            guard waiting.removeFirst().show() else { continue }
            pace = Task { [weak self, spacing] in
                try? await Task.sleep(for: spacing)
                self?.showNext()
            }
            return
        }
    }

    /// The app left the front. Nothing told what still waited, so its push may.
    func dropWaitingNotices() {
        told.subtract(waiting.flatMap(\.events))
        waiting = []
    }

    /// The person saw `events` happen, or iOS showed the push about them, so no notice tells them.
    func markTold(_ events: Set<PartnerEvent>) {
        told.formUnion(events)
    }

    /// The screen in front shows where `link` leads. The Questions tab does only with that part of its
    /// list scrolled into view.
    private func isInView(_ link: PaeoniaDeepLink) -> Bool {
        guard screen.showsLive(link) else { return false }
        guard screen == .questions else { return true }
        return questionsInView.contains(link == .topics ? .topics : .today)
    }

    func takePartnerNotices(for owner: AnyObject, with take: @escaping (PaeoniaForegroundNotice) -> Bool) {
        partnerNoticeTaker = (ObjectIdentifier(owner), take)
    }

    func stopTakingPartnerNotices(for owner: AnyObject) {
        if partnerNoticeTaker?.owner == ObjectIdentifier(owner) { partnerNoticeTaker = nil }
    }

    func consumeForegroundNotice() {
        pendingForegroundNotice = nil
    }
}
