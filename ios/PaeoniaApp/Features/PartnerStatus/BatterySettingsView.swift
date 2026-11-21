import SwiftUI

/// "Battery", the row under "Show when I'm here" in the More tab's Relationship section. Off, the
/// partner no longer sees how much battery this person's phone has. Hidden outside a couple's tabs,
/// which own the status model.
struct BatterySettingsRow: View {
    let partnerName: String

    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?

    var body: some View {
        if let status {
            NavigationLink {
                BatterySettingsView(status: status, partnerName: partnerName)
                    .analyticsScreen("settings_battery")
            } label: {
                SettingsMenuLabel(.settingsBatteryRow, systemImage: "battery.75percent", value: value(status))
            }
            .accessibilityIdentifier("settings.battery")
        }
    }

    /// Nothing shows until the saved choice has loaded, so the row never shows a guess.
    private func value(_ status: PartnerStatusModel) -> Text? {
        guard status.isSettingLoaded else { return nil }
        return Text(status.sharesBattery ? .settingsValueOn : .settingsValueOff)
    }
}

/// The switch and what it shares, one step behind the row.
private struct BatterySettingsView: View {
    let status: PartnerStatusModel
    let partnerName: String

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { status.sharesBattery }, set: save)) {
                    Text(.settingsBatteryToggle)
                }
                .disabled(!status.isSettingLoaded)
                .accessibilityIdentifier("settings.battery.toggle")
            } footer: {
                Text(.settingsBatteryFooter(partnerName))
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .paeoniaGroupedList()
        .navigationTitle(Text(.settingsBatteryRow))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save(_ shares: Bool) {
        Task {
            guard await !status.setSharesBattery(shares) else { return }
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)))
        }
    }
}
