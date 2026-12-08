import Foundation
import PostHog
import SwiftUI
import Synchronization

/// Usage statistics and crash reports, sent to Paeonia's PostHog project on EU
/// Cloud. Only Paeonia and PostHog, which stores them for us, can read them, and
/// the data is never sold.
///
/// What leaves the phone: which screens open, the names of the server functions
/// the app calls (never what is sent to them), which calls failed and the error's
/// code, when the phone's local store would not open and had to be replaced and the
/// error's code, the app version and device details, and crash stack traces. There
/// are no screen recordings.
///
/// Nothing runs until a paired person has said yes to "Help us improve
/// Paeonia?" (`UsageSharingModel`). Saying no later stops it on this phone at
/// once, and the next launch deletes what PostHog still had queued.
///
/// The key comes from the `PaeoniaPostHogProjectKey` Info.plist entry, which
/// `PAEONIA_POSTHOG_PROJECT_KEY` fills in from the xcconfig files. An empty key
/// leaves PostHog off, and every call here does nothing.
enum PaeoniaAnalytics {
    /// Server functions PostHog never hears about, whether they succeed or fail.
    /// Some are called so often, or so mechanically, that counting them says
    /// nothing about what people use. The rest would tell PostHog about reports,
    /// a relationship ending or its restore, privacy requests, data exports,
    /// account deletion, location sharing choices or a person's yes to private topics.
    nonisolated private static let uncountedFunctions: Set<String> = [
        "access:get_or_create_app_account_token",
        "access:verify_purchase",
        "admin:ban_user",
        "admin:unban_user",
        "analytics:set_usage_sharing",
        "appPresence:set_app_presence",
        "appPresence:set_shows_presence",
        "badges:sync_badge",
        "calls:call_heartbeat",
        "calls:create_call_live_ticket",
        "calls:get_call_ice_servers",
        "calls:report_call_quality",
        "chatPresence:set_chat_open",
        "chatPresence:set_chat_typing",
        "chatPresence:set_daily_chat_typing",
        "dataExport:create_data_export_download_links",
        "dataExport:delete_data_export",
        "dataExport:request_data_export",
        "dataExportStatus:get_data_export",
        "games:create_game_live_ticket",
        "games:set_game_presence",
        "identity:create_privacy_request",
        "identity:delete_account",
        "identity:ensure_current_user",
        "identity:get_privacy_requests",
        "identity:launch",
        "identity:register_user_device",
        "identity:request_account_deletion",
        "liveActivities:end_game_live_activity",
        "liveActivities:end_live_activity_install",
        "liveActivities:register_live_activity_token",
        "location:get_own_location_sharing",
        "location:get_partner_location_visibility",
        "location:report_location_device_state",
        "location:update_latest_partner_location",
        "location:update_location_sharing_preference",
        "media:get_media_signed_url",
        "memberStatus:report_battery",
        "memberStatus:refresh_partner_status",
        "memberStatus:set_shares_battery",
        "notifications:register_push_device",
        "notifications:register_widget_push_token",
        "pairing:answer_relationship_restore",
        "piccante:sample_piccante_clock",
        "relationship:leave_relationship",
        "relationship:mark_relationship_ended_notice_seen",
        "reports:submit_leave_and_report",
        "topics:get_own_private_topics_consent",
        "topics:set_private_topics_consent",
        "widget:create_widget_live_ticket",
        "widget:get_or_create_widget_canvas",
        "widget:register_widget_push_device",
    ]

    /// The local store opens before anyone can have said yes and before PostHog starts,
    /// so a failure waits here until sharing starts, and is dropped if it never does.
    nonisolated private static let replacedLocalStore = Mutex<LocalStoreOpenFailure?>(nil)

    /// Set when sharing stops while PostHog holds data. The next launch deletes
    /// PostHog's files before anything starts.
    private static let deletesLocalDataKey = "analytics.deletesLocalDataOnLaunch"

    /// Every PostHog call runs here, one after another and off the main thread.
    /// `PostHogSDK.setup` takes about 90 ms (the crash reporter walks every loaded
    /// image), and PostHog's own locks make its calls safe from any thread. A
    /// single serial queue keeps them in the order the app made them, so an opt-out
    /// can never run before the setup it follows. Nothing leaves the phone while
    /// `AnalyticsUploadGate` is closed, and the app closes it on the main thread
    /// before it queues an opt-out.
    nonisolated private static let sdkQueue = DispatchQueue(label: "no.paeonia.analytics", qos: .utility)

    /// PostHog is running, or its setup is queued, in this process. It cannot be
    /// stopped again, only muted.
    private static var isRunning = false
    /// The paired person whose use is counted, if they said yes.
    private static var sharingUserID: String?
    /// Sharing stopped in this run while PostHog held data. Its queue may still
    /// hold events from before, so nothing goes out again until a relaunch has
    /// deleted them.
    private static var isHeldUntilRelaunch = false

    /// Deletes what PostHog left on the phone when sharing stopped in an earlier run.
    static func configure() {
        guard let key = projectKey, UserDefaults.standard.bool(forKey: deletesLocalDataKey) else {
            return
        }
        deleteLocalData(projectKey: key)
        UserDefaults.standard.removeObject(forKey: deletesLocalDataKey)
    }

    /// Counts this person's use from now on, or nobody's when `userID` is nil.
    static func share(as userID: String?) {
        sharingUserID = userID
        apply()
    }

    /// The person said no after a yes, signed out, or is deleting their account.
    /// What PostHog holds for them must never go out: its queue, and crash
    /// reports that carry their identity. Files of a PostHog that has not started
    /// are deleted now. A running one is muted for the rest of the run, and the
    /// next launch deletes its files.
    static func stopSharingAndDeleteQueued() {
        sharingUserID = nil
        guard let key = projectKey else {
            return
        }
        guard isRunning else {
            deleteLocalData(projectKey: key)
            return
        }
        isHeldUntilRelaunch = true
        UserDefaults.standard.set(true, forKey: deletesLocalDataKey)
        apply()
    }

    /// The local store would not open, so the app deleted it and started an empty one.
    /// Safe from any thread.
    nonisolated static func reportReplacedLocalStore(_ error: any Error) {
        replacedLocalStore.withLock { $0 = LocalStoreOpenFailure(error) }
    }

    static func screen(_ name: String) {
        guard isActive else {
            return
        }
        sdkQueue.async {
            PostHogSDK.shared.screen(name)
        }
    }

    /// Whether this build sends anything at all, so the app can skip the
    /// question in a build without a key.
    static var isAvailable: Bool {
        projectKey != nil
    }

    private static var isActive: Bool {
        isRunning && sharingUserID != nil && !isHeldUntilRelaunch
    }

    private static func apply() {
        guard let key = projectKey else {
            return
        }
        guard let userID = sharingUserID, !isHeldUntilRelaunch else {
            AnalyticsUploadGate.isOpen.withLock { $0 = false }
            if isRunning {
                // Stops new events and crash reports. The gate holds back what
                // PostHog queued earlier.
                sdkQueue.async {
                    PostHogSDK.shared.optOut()
                }
            }
            return
        }
        let startsNow = !isRunning
        if startsNow {
            isRunning = true
            PaeoniaConvexClient.setCallObserver(record)
        }
        sdkQueue.async {
            if startsNow {
                start(projectKey: key)
            }
            identify(userID)
            sendReplacedLocalStore()
        }
        AnalyticsUploadGate.isOpen.withLock { $0 = true }
    }

    /// Counts a write as feature use, and sends a failed call to error tracking.
    nonisolated private static func record(_ outcome: PaeoniaConvexCallOutcome) {
        switch outcome {
        case let .wrote(path):
            guard !uncountedFunctions.contains(path) else {
                return
            }
            sdkQueue.async {
                PostHogSDK.shared.capture(path)
            }
        case let .failed(kind, path, error):
            guard !uncountedFunctions.contains(path),
                  let failure = FailedServerCall(kind: kind, path: path, error: error) else {
                return
            }
            sdkQueue.async {
                PostHogSDK.shared.captureException(failure, properties: failure.properties)
            }
        }
    }

    nonisolated private static func start(projectKey: String) {
        let config = PostHogConfig(projectToken: projectKey, host: "https://eu.i.posthog.com")
        // Screens are named by the app (`View.analyticsScreen`), because the
        // automatic names are SwiftUI's internal type names.
        config.captureScreenViews = false
        // PostHog must not hold a push token or read notification text.
        config.capturePushNotificationSubscriptions = false
        config.capturePushNotificationOpened = false
        config.surveys = false
        config.preloadFeatureFlags = false
        config.sessionReplay = false
        // Rage clicks send where on the screen someone tapped.
        config.rageClickConfig.enabled = false
        // Sends `$geoip_disable` with every event, so PostHog does not work out
        // where the person is from their IP address. Unlike a registered super
        // property, `reset()` cannot clear it.
        config.disableGeoIp = true
        config.errorTrackingConfig.autoCapture = true

        let session = URLSessionConfiguration.default
        session.protocolClasses = [AnalyticsUploadGate.self] + (session.protocolClasses ?? [])
        config.urlSessionConfiguration = session

        PostHogSDK.shared.setup(config)
    }

    nonisolated private static func sendReplacedLocalStore() {
        guard let failure = replacedLocalStore.withLock({ $0.take() }) else {
            return
        }
        PostHogSDK.shared.captureException(failure, properties: failure.properties)
    }

    nonisolated private static func identify(_ userID: String) {
        let sdk = PostHogSDK.shared
        sdk.optIn()
        // `identify` keeps an earlier person it was given, so a different
        // person starts from a fresh anonymous visitor first.
        let distinctID = sdk.getDistinctId()
        if distinctID != sdk.getAnonymousId(), distinctID != userID {
            sdk.reset()
        }
        sdk.identify(userID)
        #if DEBUG
        sdk.register(["debug_build": true])
        #endif
    }

    /// Deletes PostHog's files: queued events, the stored identity, and the crash
    /// reporter's waiting reports. Only safe while PostHog is not running.
    private static func deleteLocalData(projectKey: String) {
        let fileManager = FileManager.default
        if let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
           let bundleID = Bundle.main.bundleIdentifier {
            try? fileManager.removeItem(at: support.appending(path: bundleID).appending(path: projectKey))
        }
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? fileManager.removeItem(at: caches.appending(path: "com.plausiblelabs.crashreporter.data"))
        }
    }

    private static var projectKey: String? {
        guard
            let raw = Bundle.main.object(forInfoDictionaryKey: "PaeoniaPostHogProjectKey") as? String,
            !raw.hasPrefix("$(")
        else {
            return nil
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}

// URLProtocol requires `class` members, so the static-over-class rule cannot apply here.
// swiftlint:disable static_over_final_class
/// Fails every PostHog request while nobody shares. PostHog's opt-out stops new
/// events but keeps sending what it queued before, and it has no way to drop
/// that queue. A failed upload stays queued, and the next launch deletes it.
nonisolated final class AnalyticsUploadGate: URLProtocol, @unchecked Sendable {
    static let isOpen = Mutex(false)

    override class func canInit(with _: URLRequest) -> Bool {
        !isOpen.withLock { $0 }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}
// swiftlint:enable static_over_final_class

extension View {
    /// Counts a visit to this screen each time it appears.
    func analyticsScreen(_ name: String) -> some View {
        onAppear { PaeoniaAnalytics.screen(name) }
    }
}
