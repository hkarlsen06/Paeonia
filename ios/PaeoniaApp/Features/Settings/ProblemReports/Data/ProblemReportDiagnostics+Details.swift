import Foundation

extension ProblemReportDiagnostics {
    struct Detail: Identifiable {
        enum Value {
            case text(String)
            case setting(String)
            case size(String)
            case flag(Bool)
        }

        let id: CodingKeys
        let title: LocalizedStringResource
        let value: Value

        init(_ id: CodingKeys, _ title: LocalizedStringResource, _ value: Value) {
            self.id = id
            self.title = title
            self.value = value
        }

        var displayValue: String {
            switch value {
            case let .flag(enabled):
                String(localized: enabled ? .settingsValueOn : .settingsValueOff)
            case let .text(text):
                text.isEmpty ? String(localized: .problemReportDiagnosticsUnknown) : text
            case let .setting(name):
                Self.settings[name].map { String(localized: $0) } ?? name
            case let .size(size):
                Self.textSize(size)
            }
        }

        private static func textSize(_ size: String) -> String {
            if size.hasPrefix("accessibility"), let level = Int(size.dropFirst("accessibility".count)) {
                return String(localized: .problemReportDiagnosticsAccessibilitySize(level))
            }
            let sizes = ["xSmall": "XS", "small": "S", "medium": "M", "large": "L",
                         "xLarge": "XL", "xxLarge": "XXL", "xxxLarge": "XXXL"]
            return sizes[size] ?? size
        }

        private static let settings: [String: LocalizedStringResource] = [
            "light": .problemReportDiagnosticsLight, "dark": .problemReportDiagnosticsDark,
            "allowed": .problemReportDiagnosticsAllowed, "denied": .problemReportDiagnosticsDenied,
            "enabled": .settingsValueOn, "disabled": .settingsValueOff,
            "not_asked": .problemReportDiagnosticsNotAsked, "provisional": .problemReportDiagnosticsProvisional,
            "ephemeral": .problemReportDiagnosticsTemporary, "not_supported": .problemReportDiagnosticsUnsupported,
            "unknown": .problemReportDiagnosticsUnknown, "none": .problemReportDiagnosticsNone,
            "banner": .problemReportDiagnosticsBanner, "alert": .problemReportDiagnosticsAlert,
            "always": .problemReportDiagnosticsAlways, "when_authenticated": .problemReportDiagnosticsUnlocked,
            "never": .problemReportDiagnosticsNever
        ]
    }

    var details: [Detail] {
        [
            .init(.appVersion, .problemReportDiagnosticsApp, .text(appVersion)),
            .init(.appBuild, .problemReportDiagnosticsBuild, .text(appBuild)),
            .init(.osVersion, .problemReportDiagnosticsSystem, .text(osVersion)),
            .init(.deviceModel, .problemReportDiagnosticsModel, .text(deviceModel)),
            .init(.appLanguage, .problemReportDiagnosticsLanguage, .text(appLanguage)),
            .init(.locale, .problemReportDiagnosticsRegion, .text(locale)),
            .init(.timeZone, .problemReportDiagnosticsZone, .text(timeZone)),
            .init(.textSize, .problemReportDiagnosticsText, .size(textSize)),
            .init(.appearance, .problemReportDiagnosticsAppearance, .setting(appearance.rawValue)),
            .init(.voiceOver, .problemReportDiagnosticsVoice, .flag(voiceOver)),
            .init(.reduceMotion, .problemReportDiagnosticsMotion, .flag(reduceMotion)),
            .init(.lowPowerMode, .problemReportDiagnosticsPower, .flag(lowPowerMode)),
            .init(.notifications, .problemReportDiagnosticsNotifications, .setting(notifications)),
            .init(.notificationsAlert, .problemReportDiagnosticsAlerts, .setting(notificationsAlert)),
            .init(.notificationsAlertStyle, .problemReportDiagnosticsStyle, .setting(notificationsAlertStyle)),
            .init(.notificationsLockScreen, .problemReportDiagnosticsLock, .setting(notificationsLockScreen)),
            .init(.notificationsCenter, .problemReportDiagnosticsCenter, .setting(notificationsCenter)),
            .init(.notificationsSound, .problemReportDiagnosticsSounds, .setting(notificationsSound)),
            .init(.notificationsBadge, .problemReportDiagnosticsBadge, .setting(notificationsBadge)),
            .init(.notificationsScheduledDelivery, .problemReportDiagnosticsSummaryDelivery,
                  .setting(notificationsScheduledDelivery)),
            .init(.notificationsTimeSensitive, .problemReportDiagnosticsSensitive,
                  .setting(notificationsTimeSensitive)),
            .init(.notificationsShowPreviews, .problemReportDiagnosticsPreviews, .setting(notificationsShowPreviews))
        ]
    }
}
