import AppIntents
import Foundation
import Observation
import UIKit

enum PaeoniaBannerStyle: Equatable {
    case error
    /// A neutral, non-error notice used to surface a partner's update in-app
    /// while the app is open, in place of the system notification banner.
    case info
}

/// How long a banner stays before it dismisses itself.
enum PaeoniaBannerTiming: Equatable {
    /// The center's time for the banner's style.
    case standard
    case fixed(Duration)
    /// For an error the user has to deal with somewhere else, or one they must
    /// not miss, such as a report that may not have been sent.
    case untilDismissed
    /// A connection warning stops applying when the network comes back.
    case untilOnline
    /// Reconnecting still leaves an important action unconfirmed. Keep its retry guidance.
    case offlineThen(String)

    static func forFailure(_ failure: PaeoniaFailure) -> Self {
        failure == .offline ? .untilOnline : .standard
    }

    var waitsForConnection: Bool {
        switch self {
        case .untilOnline, .offlineThen: true
        default: false
        }
    }
}

struct PaeoniaBannerContent: Equatable, Identifiable {
    let id: UUID
    let style: PaeoniaBannerStyle
    let title: String?
    let message: String
    let gameKind: GameKind?
    /// Optional leading avatar (e.g. the partner's profile photo) shown in place
    /// of the style's icon.
    let imageData: Data?
    /// `imageData` decoded once here, so the banner does not decode it on every render.
    let avatar: UIImage?
    /// When true, tapping the banner invokes the host's tap handler (used to open
    /// the drawing screen from a partner-update notice).
    let isTappable: Bool
    /// SF Symbol shown instead of the style's default icon.
    let systemImage: String?
    /// Runs on tap instead of the host's tap handler. Setting it makes the banner tappable.
    let action: (() -> Void)?
    var appEntityIdentifier: EntityIdentifier?
    /// The chat whose message this banner announces. The banner leaves when that chat opens.
    var chat: ThreadChatSubject?
    /// Where the notification this banner shows leads. The banner leaves when a screen that shows it opens.
    var deepLink: PaeoniaDeepLink?
    let timing: PaeoniaBannerTiming

    init(
        id: UUID = UUID(),
        style: PaeoniaBannerStyle,
        title: String? = nil,
        message: String,
        gameKind: GameKind? = nil,
        imageData: Data? = nil,
        isTappable: Bool = false,
        systemImage: String? = nil,
        action: (() -> Void)? = nil,
        timing: PaeoniaBannerTiming = .standard
    ) {
        self.id = id
        self.style = style
        self.title = title
        self.message = message
        self.gameKind = gameKind
        self.imageData = imageData
        let avatarSize = PartnerAvatarSharingService.maxPixelSize
        self.avatar = imageData
            .flatMap { MemoryImageDecoding.downsampledImage($0, maxPixelSize: avatarSize) }
            .map { UIImage(cgImage: $0) }
        self.isTappable = isTappable || action != nil
        self.systemImage = systemImage
        self.action = action
        self.timing = timing
    }

    var titleText: String? { title?.nilIfBlank }

    static func == (lhs: PaeoniaBannerContent, rhs: PaeoniaBannerContent) -> Bool {
        lhs.id == rhs.id
            && lhs.style == rhs.style
            && lhs.title == rhs.title
            && lhs.message == rhs.message
            && lhs.gameKind == rhs.gameKind
            && lhs.imageData == rhs.imageData
            && lhs.isTappable == rhs.isTappable
            && lhs.systemImage == rhs.systemImage
            && lhs.timing == rhs.timing
            && lhs.appEntityIdentifier == rhs.appEntityIdentifier
            && lhs.chat == rhs.chat
            && lhs.deepLink == rhs.deepLink
    }

    /// Actions may capture different destinations even if their labels match.
    func canCoalesce(with other: PaeoniaBannerContent) -> Bool {
        action == nil && other.action == nil && isTappable == other.isTappable
            && timing == other.timing
            && imageData == other.imageData && systemImage == other.systemImage
            && style == other.style && title == other.title && message == other.message && gameKind == other.gameKind
            && appEntityIdentifier == other.appEntityIdentifier && chat == other.chat && deepLink == other.deepLink
    }

    static func error(
        title: String? = nil,
        message: String,
        timing: PaeoniaBannerTiming = .standard
    ) -> PaeoniaBannerContent {
        PaeoniaBannerContent(style: .error, title: title, message: message, timing: timing)
    }

    static func info(
        title: String? = nil,
        message: String,
        gameKind: GameKind? = nil,
        imageData: Data? = nil,
        isTappable: Bool = false,
        systemImage: String? = nil,
        action: (() -> Void)? = nil,
        timing: PaeoniaBannerTiming = .standard
    ) -> PaeoniaBannerContent {
        PaeoniaBannerContent(
            style: .info,
            title: title,
            message: message,
            gameKind: gameKind,
            imageData: imageData,
            isTappable: isTappable,
            systemImage: systemImage,
            action: action,
            timing: timing
        )
    }
}

@Observable
final class PaeoniaBannerCenter {
    private struct Presentation {
        var content: PaeoniaBannerContent
        let source: PaeoniaBannerSource?
    }

    private var presentation: Presentation?
    /// The current banner. During a hold it waits here and isn't drawn.
    var content: PaeoniaBannerContent? { presentation?.content }
    /// What the front host draws.
    var visibleContent: PaeoniaBannerContent? { holds.isEmpty ? content : nil }
    /// The screens that no banner may cover right now.
    private var holds: Set<UUID> = []
    /// Every place that can draw the banner, with the app root first. Only the newest
    /// draws it: a sheet or cover that mounts `.paeoniaBanner` takes over
    /// from the screen under it, and hands back when it goes away. Nested
    /// attachments therefore never show the same banner twice.
    private(set) var hosts: [UUID] = []

    private let infoDuration: Duration
    private let network: NetworkReconnectSignal
    private let isVoiceOverRunning: @MainActor () -> Bool
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var pausedBannerID: UUID?
    @ObservationIgnored private(set) var lastAcknowledgedID: UUID?
    /// The newest news that came while an error was on screen.
    @ObservationIgnored private var waitingNews: PaeoniaBannerContent?
    @ObservationIgnored private var clockWarning: PaeoniaBannerContent?

    /// Errors and actionable notices stay until dismissed so reading or operating
    /// another control never makes someone miss a problem or an available action.
    init(
        infoDuration: Duration = .seconds(4),
        network: NetworkReconnectSignal = .shared,
        isVoiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    ) {
        self.infoDuration = infoDuration
        self.network = network
        self.isVoiceOverRunning = isVoiceOverRunning
    }

    func registerHost(_ id: UUID, isRoot: Bool = false) {
        hosts.removeAll { $0 == id }
        if isRoot {
            hosts.insert(id, at: 0)
        } else {
            hosts.append(id)
        }
    }

    func unregisterHost(_ id: UUID) {
        hosts.removeAll { $0 == id }
    }

    /// True for the host that should draw the banner right now.
    func isActiveHost(_ id: UUID) -> Bool {
        hosts.last == id
    }

    /// Takes the banner away and keeps new ones back until `release`, for a moment that nothing
    /// may cover. Everything that removes or replaces a banner still works, so only what still
    /// matters shows afterwards. Calls don't show here, so they are never held.
    func hold(_ id: UUID) {
        holds.insert(id)
        guard let presentation else { return }
        if case .chatLoad = presentation.source {
            // The chat has closed, and it loads again when it opens.
            dismiss()
        } else if lifetime(of: presentation.content) != nil {
            // It has been on screen, and it was about to go by itself.
            dismiss()
        }
    }

    func release(_ id: UUID) {
        guard holds.remove(id) != nil, holds.isEmpty, let content else { return }
        tell(of: content)
        // A connection warning has been watching for the network all along.
        if !content.timing.waitsForConnection { scheduleDismiss(of: content) }
    }

    deinit { dismissTask?.cancel() }

    /// Repeating the same notice restarts its timer without a second haptic or animation.
    func show(_ content: PaeoniaBannerContent, for source: PaeoniaBannerSource? = nil) {
        if let current = presentation, current.source == source, current.content.canCoalesce(with: content) {
            if !content.timing.waitsForConnection { scheduleDismiss(of: current.content) }
            return
        }

        pausedBannerID = nil
        presentation = Presentation(content: content, source: source)
        tell(of: content)
        scheduleDismiss(of: content)
    }

    private func tell(of banner: PaeoniaBannerContent) {
        guard holds.isEmpty else { return }
        switch banner.style {
        case .error:
            PaeoniaHaptics.validationError()
        case .info:
            PaeoniaHaptics.bannerReceived()
        }
        announce(banner)
    }

    /// Shows news that arrived by itself, such as the partner's message or a notification.
    /// An error stays until dismissed, so the news waits for it instead of replacing it unread.
    /// The answer to the person's own action goes through `show`, because it may be the retry
    /// that fixed the error.
    func showNews(_ content: PaeoniaBannerContent) {
        if self.content?.style == .error {
            waitingNews = content
        } else {
            // Older news must not come back after this.
            waitingNews = nil
            show(content, for: .news)
        }
    }

    /// The screen can report its own send error before or after the clock refusal.
    /// Keep its retry action available and the clock advice until the user dismisses it.
    func showClockWarning(_ message: String) {
        guard clockWarning == nil else { return }
        let warning = PaeoniaBannerContent.error(message: message)
        clockWarning = warning
        if content?.style != .error { show(warning) }
    }

    /// A session can end at the same time the root posts its signed-out explanation.
    func resetForSessionChange(signedOut: Bool) {
        clockWarning = nil
        waitingNews = nil
        if signedOut, presentation?.source == .sessionEnded { return }
        dismiss()
    }

    func clearPartnerBanners() {
        waitingNews = nil
        switch presentation?.source {
        case .news, .partnerContent, .firstSteps, .storyPost, .locationPermission, .waitingForAnswer,
             .chatDelivery, .chatEdit, .chatLoad, .openDailyChat:
            dismiss()
        default:
            break
        }
    }

    func dismiss(for source: PaeoniaBannerSource) {
        guard presentation?.source == source else { return }
        dismiss()
    }

    func networkRestored() {
        guard let current = content else { return }
        switch current.timing {
        case .untilOnline:
            dismiss()
        case let .offlineThen(message):
            let updated = PaeoniaBannerContent.error(title: current.title, message: message, timing: .untilDismissed)
            presentation?.content = updated
            scheduleDismiss(of: updated)
            announce(updated)
        default:
            break
        }
    }

    func dismiss() {
        if let clockWarning {
            guard content?.id == clockWarning.id else {
                show(clockWarning)
                return
            }
            self.clockWarning = nil
        }
        dismissTask?.cancel()
        dismissTask = nil
        pausedBannerID = nil
        presentation = nil
        if let waitingNews {
            self.waitingNews = nil
            show(waitingNews, for: .news)
        }
    }

    /// Only a deliberate tap or swipe acknowledges a notice. Losing access never does.
    func acknowledge(id: UUID) {
        guard content?.id == id else { return }
        lastAcknowledgedID = id
        dismiss()
    }

    /// Dismisses the banner if it announces a message in `chat`, which is now on screen.
    func dismiss(announcing chat: ThreadChatSubject) {
        dismissChatNotices { $0 == chat }
    }

    func dismissChatNotices(where isStale: (ThreadChatSubject) -> Bool) {
        if let chat = waitingNews?.chat, isStale(chat) { waitingNews = nil }
        if let chat = content?.chat, isStale(chat) { dismiss() }
    }

    /// Dismisses the banner, and drops waiting news, about what `screen` shows live, which is now on screen.
    func dismiss(shownLiveOn screen: ForegroundScreen) {
        if let link = waitingNews?.deepLink, screen.showsLive(link) { waitingNews = nil }
        guard let link = content?.deepLink, screen.showsLive(link) else {
            return
        }

        dismiss()
    }

    /// Holds or restarts the auto-dismiss timer while a finger is on the banner,
    /// so it never disappears out from under a drag.
    func setDismissTimerPaused(_ paused: Bool, for id: UUID) {
        guard let current = content, current.id == id, !current.timing.waitsForConnection else { return }
        pausedBannerID = paused ? id : nil
        if paused {
            dismissTask?.cancel()
            dismissTask = nil
        } else if dismissTask == nil {
            scheduleDismiss(of: current)
        }
    }

    private func scheduleDismiss(of banner: PaeoniaBannerContent) {
        dismissTask?.cancel()
        dismissTask = nil
        if banner.timing.waitsForConnection {
            watchForReconnect(id: banner.id)
            return
        }
        guard holds.isEmpty, pausedBannerID != banner.id, let duration = lifetime(of: banner) else { return }
        let id = banner.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else {
                return
            }

            if self?.content?.id == id { self?.dismiss() }
        }
    }

    /// Nil for a banner that stays until a person or an event removes it.
    private func lifetime(of banner: PaeoniaBannerContent) -> Duration? {
        guard banner.style != .error, !banner.isTappable, !isVoiceOverRunning() else { return nil }
        return switch banner.timing {
        case .standard: infoDuration
        case let .fixed(duration): duration
        case .untilDismissed, .untilOnline, .offlineThen: nil
        }
    }

    private func watchForReconnect(id: UUID) {
        let reconnects = network.reconnects(includingForeground: false)
        dismissTask = Task { [weak self] in
            for await _ in reconnects {
                guard !Task.isCancelled, self?.content?.id == id else { return }
                self?.networkRestored()
                return
            }
        }
    }

    private func announce(_ banner: PaeoniaBannerContent) {
        guard holds.isEmpty else { return }
        let text = [banner.title?.nilIfBlank, banner.message.nilIfBlank]
            .compactMap { $0 }
            .joined(separator: ". ")
        // Errors are the app's own words. One can come while a purchase or permission prompt puts the
        // App Lock's cover up for a moment.
        if banner.style == .error {
            AccessibilityNotification.Announcement(text).post()
        } else {
            ScreenAnnouncement(text).post()
        }
    }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
