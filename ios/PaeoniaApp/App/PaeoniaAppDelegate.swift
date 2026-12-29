import Foundation
import UIKit
import UserNotifications
#if DEBUG
import OSLog
#endif

/// SwiftUI's `App` lifecycle does not surface APNs device-token or silent-push
/// callbacks, so these go through a `UIApplicationDelegate` bridged via
/// `@UIApplicationDelegateAdaptor`.
final class PaeoniaAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private let pushRegistration = PushRegistrationServiceFactory.shared
    private let widgetSync: any WidgetCanvasSyncing = WidgetCanvasSyncServiceFactory.makeDefault()
    private let identityStore = WidgetSyncIdentityStore.shared

    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Push"
    )
    #endif

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Required so a tapped widget alert (and foreground presentation) reaches
        // the delegate methods below.
        UNUserNotificationCenter.current().delegate = self
        Task.detached(priority: .utility) { PaeoniaNotificationCategory.registerAll() }
        // iOS relaunches a closed app in the background after a significant
        // move. The location manager must be ready before this returns so the
        // position reaches it.
        LocationUpdateController.resumeOnceReadable()
        // iOS launches a closed app in the background to run the task, so the handler must exist
        // before this returns.
        BatteryRefreshTask.register()
        // A VoIP push launches a closed app to ring. PushKit and the system call UI must
        // exist before this returns, signed in or not.
        _ = CallCenter.shared
        // Off the main thread, because setting the category can block for a moment.
        Task.detached(priority: .utility) { PaeoniaAudioSession.useAmbient() }
        // A privacy purge's map tile clear that the app quit before MapLibre finished. Before
        // any map view exists, so MapLibre runs it ahead of every map read.
        MapTileCache.shared.finishPendingClear()
        return true
    }

    /// iOS starts or wakes the app when something it did for it is done. Each kind has its own prefix.
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String
    ) async {
        if identifier.hasPrefix(BackgroundUploadSessions.identifierPrefix) {
            await UploadTransfers.shared.receive(identifier)
            await BackgroundSending.shared.wake(for: "upload")
        } else if identifier.hasPrefix(ShareWake.prefix) {
            ShareWake.end(identifier)
            await BackgroundSending.shared.wake(for: "share")
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        CallCenter.shared.endCallBeforeTermination()
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = PaeoniaSceneDelegate.self
        return configuration
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.paeoniaHexString
        Task {
            await pushRegistration.registerDevice(pushToken: token)
            #if DEBUG
            let settings = await NotificationSettingsSnapshot.current()
            logger.debug("Notification settings: \(settings.logSummary, privacy: .public)")
            #endif
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        #if DEBUG
        logger.error("Remote notification registration failed: \(error.logDescription)")
        #endif
    }

    /// Silent (content-available) push: wake, pull the partner's latest drawing
    /// into the widget, and report whether new data arrived.
    ///
    /// `nonisolated` because the protocol requirement is nonisolated and
    /// `userInfo` is not `Sendable`. Only the id of a taken-back message is read from it.
    nonisolated func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        let type = userInfo["type"] as? String
        // On its own, because it has its own time from iOS and nothing here needs it.
        Task { await BackgroundSending.shared.wakeIfSharesWait(for: "push") }
        // Any wake is a chance to tell the partner the battery level. The policy keeps it rare.
        if identityStore.load().currentUserID != nil {
            // A push can launch a closed app before Clerk has read its saved session, or while the
            // phone had not been unlocked since it restarted.
            if await PaeoniaClerk.loadedAccountID() == nil {
                await LiveAuthGateway.loadClerkSessionLockedAtLaunch()
            }
            // `battery_wake`: the partner is looking at an old level, so it goes even if it barely moved.
            await MemberStatusReporter.shared.reportBattery(force: type == "battery_wake")
        }
        if type == "battery_wake" {
            return .newData
        }
        // A pause on location sharing just ended. Send where the phone is now.
        if type == "location_pause_ended" {
            guard PaeoniaLocalStore.isReadable else { return .noData }
            await LocationUpdateController.shared.shareAfterPauseEnded()
            return .newData
        }
        // The sender took a message back. Its alert goes, and so do its text and files in the
        // chat history on this phone, which would otherwise show it until the chat is opened.
        if let deletedMessageID = DeliveredNotifications.deletedMessageID(in: userInfo) {
            await clearTakenBackMessage(deletedMessageID)
            return .newData
        }
        if type == "badge_update" {
            await DeliveredNotifications.reconcile()
            return .newData
        }
        // A partner on 1.0.2 or earlier can still send a photo for the widget this version doesn't have.
        if type == "widget_photo_updated" {
            return .noData
        }
        // The partner's celebration waits for this phone's check and shares, and the
        // widget can show their drawing only once the keys open.
        if type == "partner_joined" {
            await PairingShares.afterPartnerJoined()
        }
        // The canvas service reloads the widget when it writes new files. An
        // extra reload here would spend the widget's daily budget on every push.
        await widgetSync.sync(identity: identityStore.load())
        await DeliveredNotifications.reconcile()
        return .newData
    }

    nonisolated private func clearTakenBackMessage(_ messageID: UUID) async {
        await DeliveredNotifications.clearMessages([messageID])
        // After a restart the phone's database can't be opened before the first unlock. The message then goes the next
        // time its chat is opened, when everything the phone has of the chat is read again.
        guard PaeoniaLocalStore.isReadable, let ownerUserID = identityStore.load().currentUserID else { return }
        await ThreadChatServiceFactory.makeDefault().applyRemoteDeletion(ownerUserID: ownerUserID, messageID: messageID)
    }

    /// Reminders the app sends about the partner, which name them but are not something they did.
    nonisolated private static let remindersAboutThePartner: Set<String> = [
        "date_reminder", "streak_reminder", "streak_save",
    ]

    /// Pushes the open app already shows on every screen, so a notice would say it twice. A push about
    /// something one screen shows, such as the partner's answer, waits for `ForegroundScreen` instead.
    nonisolated private static let typesShownOnEveryScreen: Set<String> = [
        // The chat feed shows the partner's message in their picture or a banner, outside its own chat
        // (`MainTabView.announcePartnerMessage`).
        "thread_message_sent",
        // The open app plays the pairing celebration the moment the partner joins.
        "partner_joined",
        // The open app shows the question to bring a relationship back, and the answer pairs it at once.
        "relationship_restore",
        // The partner's avatar says it from the live location state (`MainTabPresenceObserver`).
        "location_sharing_started",
        // The call rang in the open app, which said it was missed, and Just us keeps its row.
        "missed_call",
        // The open app has Just us one tap away, so it does not ask "Send a reply?" in a banner.
        CallDeclineReplyNotice.type,
        // The open app's call screen says the microphone is off, with Open Settings.
        CallMicrophoneNotice.type,
    ]

    /// Foreground pushes never show a system banner, play a push sound or enter
    /// Notification Center. Live activity uses its existing screen cues. Other
    /// notices use the app banner and keep their notification destination.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        completionHandler(Self.presentInForeground(content))
    }

    /// Shows a push that arrived while the app is open the way the open app shows it, and returns
    /// how the system should present it. Developer scenarios call it with a push they make up.
    @discardableResult
    nonisolated static func presentInForeground(_ content: UNNotificationContent) -> UNNotificationPresentationOptions {
        let type = pushType(of: content)
        if isGameActivity(type, content.userInfo) {
            Task { @MainActor in
                LiveFeedDemand.shared.touch([.gameTurns])
            }
        }
        if let notice = foregroundNotice(for: content) {
            Task { @MainActor in
                PaeoniaNotificationRouter.shared.presentForegroundNotice(notice)
            }
        }
        // Keep this independent of notification type, including future types.
        // Badge-only pushes still update the icon without interrupting the person.
        return type == "badge_update" ? [.badge] : []
    }

    /// The in-app notice for a push that arrived while the app is open, or nil when the app shows it
    /// another way. The router still holds it back on a screen that shows it live.
    nonisolated static func foregroundNotice(for content: UNNotificationContent) -> PaeoniaForegroundNotice? {
        let userInfo = content.userInfo
        let type = pushType(of: content)
        // Partners on 1.0.2 or earlier can send a photo to a widget this version doesn't have.
        guard type != "badge_update", type != "widget_photo_updated",
              !isToldByGamesFeed(type, userInfo), !typesShownOnEveryScreen.contains(type)
        else { return nil }
        let title = content.title
        let body = content.body
        guard !title.isEmpty || !body.isEmpty else { return nil }
        // Communication notifications can lose custom fields when rewritten.
        // Their thread identifier survives, so it also identifies drawings and chat.
        let isWidgetUpdate = type == "widget_updated"
            || (userInfo["route"] as? String) == "widget"
            || content.threadIdentifier == "widget"
        let deepLink = isWidgetUpdate ? .widgetDrawing : PaeoniaDeepLink(notificationUserInfo: userInfo)
        let showsPartnerAvatar = isWidgetUpdate || userInfo["actor_user_id"] is String
        return PaeoniaForegroundNotice(
            title: title.isEmpty ? nil : title, message: body, deepLink: deepLink,
            showsPartnerAvatar: showsPartnerAvatar,
            isPartnersDoing: showsPartnerAvatar && !remindersAboutThePartner.contains(type),
            events: PartnerEvent.told(byPushOf: type, userInfo)
        )
    }

    nonisolated private static func pushType(of content: UNNotificationContent) -> String {
        (content.userInfo["type"] as? String)
            ?? (content.threadIdentifier.hasPrefix("chat:") ? "thread_message_sent" : "")
    }

    nonisolated private static func isGameActivity(_ type: String, _ userInfo: [AnyHashable: Any]) -> Bool {
        type.hasPrefix("game_") || (type == "reaction_added" && userInfo["game_kind"] is String)
    }

    /// A turn or an ending, which `GamesViewModel.waits` tells. No feed says that the partner asked to
    /// play, and Piccante's feed doesn't say when a turn began, so their pushes tell those.
    nonisolated private static func isToldByGamesFeed(_ type: String, _ userInfo: [AnyHashable: Any]) -> Bool {
        let isPiccantesTurn = userInfo["game_kind"] as? String == GameKind.piccante.rawValue
            && (type == "game_turn_ready" || type == "game_result")
        return isGameActivity(type, userInfo) && type != "game_invite" && !isPiccantesTurn
    }

    /// Tapping a notification routes through the typed SwiftUI deep-link relay.
    ///
    /// Uses the completion-handler form (not the `async` variant): UIKit calls it
    /// on the main thread and performs snapshot/state-restoration work right after
    /// it returns, and that work asserts it is on the main thread. The `async`
    /// variant runs on a background cooperative thread and crashes UIApplication
    /// when that post-completion work fires off-main.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let userInfo = content.userInfo
        let seen = PartnerEvent.told(byPushOf: Self.pushType(of: content), userInfo)
        Task { @MainActor in PaeoniaNotificationRouter.shared.markTold(seen) }

        // A button under the notification (reply, heart) runs without opening the app. iOS keeps
        // the app awake until the completion handler runs, and that call must stay on the main thread.
        if PaeoniaNotificationActionID.isQuickAction(response.actionIdentifier) {
            let actionID = response.actionIdentifier
            let replyText = (response as? UNTextInputNotificationResponse)?.userText
            let push = NotificationQuickActionPush(userInfo: userInfo)
            nonisolated(unsafe) let finish = completionHandler
            Task { @MainActor in
                await NotificationQuickActionHandler.handle(actionID: actionID, replyText: replyText, push: push)
                finish()
            }
            return
        }

        if userInfo["type"] as? String == CallMicrophoneNotice.type {
            Task { @MainActor in
                if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) }
            }
            completionHandler()
            return
        }

        // Now and Tonight under an ask to talk, Call under a planned call's reminder and Call back under
        // a missed call open the app on the chat, with the call or the time picker waiting for it.
        let talkMessageID = (userInfo["message_id"] as? String).flatMap(UUID.init(uuidString:))
        let actionID = response.actionIdentifier
        let call = CallStartRequest(
            actionID: actionID, push: NotificationQuickActionPush(userInfo: userInfo),
            isVideo: userInfo["video"] as? Bool == true)
        if let deepLink = PaeoniaDeepLink(notificationUserInfo: userInfo) {
            Task { @MainActor in
                PaeoniaNotificationRouter.shared.route(deepLink)
                if let call {
                    CallStartRequests.shared.leave(call)
                } else if actionID == PaeoniaNotificationActionID.talkTonight, let talkMessageID {
                    TalkTonightRequests.shared.leave(talkMessageID)
                }
            }
        }
        completionHandler()
    }
}
