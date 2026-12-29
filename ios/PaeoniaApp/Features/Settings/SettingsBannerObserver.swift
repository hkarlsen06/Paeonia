import SwiftUI

/// Shows how a save on You went, wherever the person is by then. It sits behind the tabs, because
/// You is gone once the person leaves it, and its own `onChange` waited until the person came back
/// from the profile page.
struct SettingsBannerObserver: View {
    let viewModel: SettingsViewModel
    let editors: SettingsEditors
    let partnerName: String
    let bannerCenter: PaeoniaBannerCenter

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: viewModel.notice) { _, notice in
                guard let notice else { return }
                showBanner(for: notice)
                viewModel.dismissNotice()
            }
            .onChange(of: editors.profile.event) { _, event in
                guard let event else { return }
                showBanner(for: event)
                editors.profile.consumeEvent()
            }
            .onChange(of: editors.nickname.event) { _, event in
                guard let event else { return }
                bannerCenter.show(event.banner, for: .partnerContent)
                editors.nickname.consumeEvent()
            }
    }

    private func showBanner(for event: ProfileEditorViewModel.Event) {
        switch event {
        case .saved:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsProfileSavedTitle),
                    message: String(localized: .settingsProfileSavedMessage(partnerName)),
                    systemImage: "person.crop.circle.fill"
                ), for: .partnerContent
            )
        case .saveFailed:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsProfileSaveFailedTitle),
                    message: String(localized: .settingsProfileSaveFailedMessage)
                )
            )
        case .photoLoadFailed:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsProfilePhotoLoadFailedTitle),
                    message: String(localized: .settingsProfilePhotoLoadFailedMessage)
                )
            )
        }
    }

    private func showBanner(for notice: SettingsViewModel.Notice) {
        switch notice {
        case let .saveFailed(setting):
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsNotificationsSaveErrorTitle),
                    message: String(localized: .settingsNotificationsSaveErrorMessage)
                ),
                for: .notificationSetting(setting)
            )
        case .leaveFailed:
            bannerCenter.show(.error(message: String(localized: .pairingUnpairFailed)), for: .leaveRelationship)
        case .purchasesRestored:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsPurchasesRestoredTitle),
                    message: String(localized: .settingsPurchasesRestoredMessage), systemImage: "arrow.clockwise"
                )
            )
        case .noPurchasesToRestore:
            bannerCenter.show(
                .info(
                    title: String(localized: .settingsPurchasesNoneTitle),
                    message: String(localized: .settingsPurchasesNoneMessage), systemImage: "arrow.clockwise"
                )
            )
        case let .restorePurchasesFailed(failure):
            bannerCenter.show(.error(
                title: String(localized: .settingsPurchasesFailedTitle),
                message: String(localized: failure.restorePurchasesMessage),
                timing: .forFailure(failure)
            ))
        case .purchaseLinkedToAnotherAccount:
            bannerCenter.show(
                .error(
                    title: String(localized: .settingsPurchasesLinkedElsewhereTitle),
                    message: String(localized: .settingsPurchasesLinkedElsewhereMessage),
                    timing: .untilDismissed
                )
            )
        }
    }
}

private extension PaeoniaFailure {
    /// Only a phone without a connection is told to check it.
    var restorePurchasesMessage: LocalizedStringResource {
        self == .offline ? .commonOfflineMessage : .commonActionFailedMessage
    }
}
