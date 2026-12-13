import UserNotifications

/// Requests and reports the system notification permission used for the
/// partner's widget drawing alerts. Silent refresh pushes never need this; only
/// the visible banner does.
nonisolated protocol PushAuthorizationProviding: Sendable {
    /// True only while iOS has not asked the user for a notification choice.
    /// The app uses this to avoid showing its primer after a choice has already
    /// been made in the system dialog or Settings.
    func isNotDetermined() async -> Bool

    /// Prompts for permission only the first time (status `.notDetermined`), so
    /// it is safe to call on every transition into the paired state.
    /// Returns true only after iOS has a settled authorization status.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool

    /// True once the user has actively turned notifications off in iOS Settings,
    /// so the settings screen can point them back there.
    func isDenied() async -> Bool
}

extension PushAuthorizationProviding {
    // swiftlint:disable async_without_await
    /// Conservative default for lightweight test doubles and feature clients
    /// that only need denial reporting. Production overrides this below.
    func isNotDetermined() async -> Bool {
        false
    }
    // swiftlint:enable async_without_await
}

struct PushAuthorizationService: PushAuthorizationProviding {
    func isNotDetermined() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else {
            return true
        }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await center.notificationSettings().authorizationStatus != .notDetermined
    }

    func alertsEnabled() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }

    func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

/// Granular snapshot of iOS `UNNotificationSettings`, used for problem-report
/// diagnostics and debug logging when diagnosing missed or silent pushes.
nonisolated struct NotificationSettingsSnapshot: Equatable, Sendable {
    let authorization: String
    let alert: String
    let alertStyle: String
    let lockScreen: String
    let notificationCenter: String
    let sound: String
    let badge: String
    let scheduledDelivery: String
    let timeSensitive: String
    let showPreviews: String

    init(_ settings: UNNotificationSettings) {
        authorization = Self.authorizationValue(settings.authorizationStatus)
        alert = Self.settingValue(settings.alertSetting)
        alertStyle = Self.alertStyleValue(settings.alertStyle)
        lockScreen = Self.settingValue(settings.lockScreenSetting)
        notificationCenter = Self.settingValue(settings.notificationCenterSetting)
        sound = Self.settingValue(settings.soundSetting)
        badge = Self.settingValue(settings.badgeSetting)
        scheduledDelivery = Self.settingValue(settings.scheduledDeliverySetting)
        timeSensitive = Self.settingValue(settings.timeSensitiveSetting)
        showPreviews = Self.showPreviewsValue(settings.showPreviewsSetting)
    }

    static func current() async -> Self {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return Self(settings)
    }

    var logSummary: String {
        "auth=\(authorization) alert=\(alert) style=\(alertStyle) lockScreen=\(lockScreen) "
            + "center=\(notificationCenter) sound=\(sound) badge=\(badge) "
            + "scheduled=\(scheduledDelivery) timeSensitive=\(timeSensitive) previews=\(showPreviews)"
    }

    private static func authorizationValue(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized: "allowed"
        case .denied: "denied"
        case .notDetermined: "not_asked"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    private static func settingValue(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: "enabled"
        case .disabled: "disabled"
        case .notSupported: "not_supported"
        @unknown default: "unknown"
        }
    }

    private static func alertStyleValue(_ style: UNAlertStyle) -> String {
        switch style {
        case .none: "none"
        case .banner: "banner"
        case .alert: "alert"
        @unknown default: "unknown"
        }
    }

    private static func showPreviewsValue(_ setting: UNShowPreviewsSetting) -> String {
        switch setting {
        case .always: "always"
        case .whenAuthenticated: "when_authenticated"
        case .never: "never"
        @unknown default: "unknown"
        }
    }
}
