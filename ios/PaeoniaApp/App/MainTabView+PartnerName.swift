import SwiftUI

/// The card on Us that offers the partner's name in notifications (`HomePartnerNameCard`).
extension MainTabView {
    private var settings: SettingsViewModel { models.settings(userID: identity.currentUserID) }

    /// Reads the notification settings once the tabs have arrived. The card needs them, and a second
    /// phone learns here that its notifications name the partner.
    func offeringPartnerName(on content: some View) -> some View {
        content
            .task(id: introGatedLoadKey) {
                guard introGatedLoadKey.introComplete, identity.currentUserID != nil else { return }
                await settings.loadNotificationSettings()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, hasArrived, identity.currentUserID != nil else { return }
                // iOS may have been asked, or changed in the Settings app.
                Task { await settings.refreshSystemNotificationStatus() }
            }
    }

    /// What the card's button does. Nil hides the card: during the first day, without a name, while
    /// iOS allows no notifications, and once the setting is on.
    var namePartnerInNotifications: (() async -> Void)? {
        guard hasArrived, identity.currentUserID != nil, firstStepsModel.progress != nil,
              let partnerName = identity.partnerDisplayName?.trimmedNonEmpty,
              settings.isNotificationSettingsLoaded, settings.systemNotificationPermission == .allowed,
              !settings.isEnabled(.partnerName) else { return nil }
        return { await turnOnPartnerName(partnerName) }
    }

    private func turnOnPartnerName(_ partnerName: String) async {
        let setting = NotificationSetting.preference(.partnerName)
        await settings.setNotificationPreference(.partnerName, enabled: true)
        if settings.isEnabled(.partnerName) {
            bannerCenter.show(
                .info(
                    title: String(localized: .homePartnerNameNotificationsDoneTitle(partnerName)),
                    message: String(localized: .homePartnerNameNotificationsDoneMessage), systemImage: "bell"
                ),
                for: .notificationSetting(setting)
            )
        } else {
            // The card is back. `SettingsBannerObserver` would show the same banner, so drop its notice.
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsNotificationsSaveErrorTitle),
                    message: String(localized: .settingsNotificationsSaveErrorMessage)
                ),
                for: .notificationSetting(setting)
            )
            settings.dismissNotice()
        }
    }
}
