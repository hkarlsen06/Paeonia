import SwiftUI

/// "Show in Contacts", the switch at the end of the You tab's Relationship section. On opens the
/// explanation, which adds Paeonia to the person's card for the partner or makes one. Off takes
/// Paeonia's rows off that card, or deletes the one Paeonia made.
struct PartnerContactSettingsRow: View {
    let partner: PartnerContact.Partner

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var explains = false
    @State private var isSaving = false
    private var contact = PartnerContact.shared

    init(partner: PartnerContact.Partner) {
        self.partner = partner
    }

    var body: some View {
        SettingsToggleRow(
            title: .settingsPartnerContactTitle,
            systemImage: "person.crop.circle.fill",
            isOn: Binding(get: { contact.isLinked }, set: change),
            isLoaded: true,
            isSaving: isSaving
        ) {
            Text(.settingsPartnerContactFooter(partner.name))
        }
        .accessibilityIdentifier("settings.partnerContact")
        .modifier(PartnerContactAsking(
            isPresented: $explains, partner: partner, analyticsScreen: "partner_contact_primer"))
    }

    private func change(_ isOn: Bool) {
        if isOn {
            explains = true
        } else {
            save {
                if await contact.unlink() {
                    bannerCenter.dismiss(for: .partnerContact)
                } else {
                    bannerCenter.show(
                        .error(message: String(localized: .commonActionFailedMessage)), for: .partnerContact
                    )
                }
            }
        }
    }

    private func save(_ work: @escaping @MainActor () async -> Void) {
        isSaving = true
        Task {
            await work()
            isSaving = false
        }
    }
}
