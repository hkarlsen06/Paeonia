import SwiftUI

/// "Share my battery", the switch under "Show when I'm here" in the You tab's Relationship
/// section. Off, the partner no longer sees how much battery this person's phone has. Hidden
/// outside a couple's tabs, which own the status model.
struct BatterySettingsRow: View {
    let partnerName: String

    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        if let status {
            SettingsToggleRow(
                title: .settingsBatteryToggle,
                systemImage: "battery.75percent",
                isOn: Binding(get: { status.sharesBattery }, set: { save($0, status) }),
                isLoaded: status.isSettingLoaded
            ) {
                Text(.settingsBatteryFooter(partnerName))
            }
        }
    }

    private func save(_ shares: Bool, _ status: PartnerStatusModel) {
        Task {
            if await status.setSharesBattery(shares) {
                bannerCenter.dismiss(for: .batterySharing)
            } else {
                bannerCenter.show(
                    .error(message: String(localized: .commonActionFailedMessage)), for: .batterySharing
                )
            }
        }
    }
}
