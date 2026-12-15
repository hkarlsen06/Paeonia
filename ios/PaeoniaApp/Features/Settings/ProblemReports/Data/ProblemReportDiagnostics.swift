import Foundation
import SwiftUI
import UIKit

/// What a problem report tells the developer about the phone and the app
/// (`problemReportDiagnostics` in `backend/convex/lib/validators.ts`). Nothing here comes from
/// the relationship or from anything the person wrote.
nonisolated struct ProblemReportDiagnostics: Encodable, Equatable, Sendable {
    nonisolated enum Appearance: String, Encodable, Sendable {
        case light
        case dark
    }

    let appVersion: String
    let appBuild: String
    let osVersion: String
    /// The hardware identifier, such as `iPhone17,1`.
    let deviceModel: String
    let appLanguage: String
    let locale: String
    let timeZone: String
    let textSize: String
    let appearance: Appearance
    let voiceOver: Bool
    let reduceMotion: Bool
    let lowPowerMode: Bool
    let notifications: String
    let notificationsAlert: String
    let notificationsAlertStyle: String
    let notificationsLockScreen: String
    let notificationsCenter: String
    let notificationsSound: String
    let notificationsBadge: String
    let notificationsScheduledDelivery: String
    let notificationsTimeSensitive: String
    let notificationsShowPreviews: String

    enum CodingKeys: String, CodingKey, CaseIterable, Sendable {
        case appVersion = "app_version"
        case appBuild = "app_build"
        case osVersion = "os_version"
        case deviceModel = "device_model"
        case appLanguage = "app_language"
        case locale
        case timeZone = "time_zone"
        case textSize = "text_size"
        case appearance
        case voiceOver = "voice_over"
        case reduceMotion = "reduce_motion"
        case lowPowerMode = "low_power_mode"
        case notifications
        case notificationsAlert = "notifications_alert"
        case notificationsAlertStyle = "notifications_alert_style"
        case notificationsLockScreen = "notifications_lock_screen"
        case notificationsCenter = "notifications_center"
        case notificationsSound = "notifications_sound"
        case notificationsBadge = "notifications_badge"
        case notificationsScheduledDelivery = "notifications_scheduled_delivery"
        case notificationsTimeSensitive = "notifications_time_sensitive"
        case notificationsShowPreviews = "notifications_show_previews"
    }
}

extension ProblemReportDiagnostics {
    /// The phone and app as they are now. The text size and appearance come from the screen.
    @MainActor
    static func current(dynamicTypeSize: DynamicTypeSize, colorScheme: ColorScheme) async -> Self {
        let info = Bundle.main.infoDictionary
        let notifications = await NotificationSettingsSnapshot.current()
        return Self(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "",
            appBuild: info?["CFBundleVersion"] as? String ?? "",
            osVersion: UIDevice.current.systemVersion,
            deviceModel: hardwareModel,
            appLanguage: Bundle.main.preferredLocalizations.first ?? "",
            locale: Locale.current.identifier,
            timeZone: TimeZone.current.identifier,
            textSize: String(describing: dynamicTypeSize),
            appearance: colorScheme == .dark ? .dark : .light,
            voiceOver: UIAccessibility.isVoiceOverRunning,
            reduceMotion: UIAccessibility.isReduceMotionEnabled,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            notifications: notifications.authorization,
            notificationsAlert: notifications.alert,
            notificationsAlertStyle: notifications.alertStyle,
            notificationsLockScreen: notifications.lockScreen,
            notificationsCenter: notifications.notificationCenter,
            notificationsSound: notifications.sound,
            notificationsBadge: notifications.badge,
            notificationsScheduledDelivery: notifications.scheduledDelivery,
            notificationsTimeSensitive: notifications.timeSensitive,
            notificationsShowPreviews: notifications.showPreviews
        )
    }

    /// `iPhone17,1` on a phone. The simulator names the model it simulates.
    private static var hardwareModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { bytes in
            String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) ?? ""
        }
    }
}
