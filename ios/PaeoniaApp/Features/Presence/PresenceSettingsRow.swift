import SwiftUI

/// "Show when I'm here", the switch under location sharing in the You tab's Relationship
/// section. Off, the partner no longer sees this person's avatar and where they are, and this
/// person no longer sees the partner's. Hidden outside a couple's tabs, which own the presence
/// model.
struct PresenceSettingsRow: View {
    static let scrollID = "settings.presence"

    let partnerName: String

    @Environment(PartnerPresenceModel.self) private var presence: PartnerPresenceModel?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        if let presence {
            SettingsToggleRow(
                title: .settingsPresenceToggle,
                systemImage: "person.wave.2.fill",
                isOn: Binding(get: { presence.showsPresence }, set: { save($0, presence) }),
                isLoaded: presence.isSettingLoaded
            ) {
                Text(.settingsPresenceFooter(partnerName))
            }
        }
    }

    private func save(_ shows: Bool, _ presence: PartnerPresenceModel) {
        Task {
            if await presence.setShowsPresence(shows) {
                bannerCenter.dismiss(for: .presenceSharing)
            } else {
                bannerCenter.show(
                    .error(message: String(localized: .commonActionFailedMessage)), for: .presenceSharing
                )
            }
        }
    }
}
