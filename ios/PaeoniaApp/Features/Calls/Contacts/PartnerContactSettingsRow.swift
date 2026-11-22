import SwiftUI

/// "Show in Contacts", the switch at the end of the More tab's Relationship section. On opens the
/// explanation, which adds the partner's card. Off deletes the card.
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
        .sheet(isPresented: $explains) {
            PartnerContactPrimerView(
                partnerName: partner.name,
                onAdd: {
                    explains = false
                    save { await PartnerContactAdding.add(partner, banners: bannerCenter) }
                },
                onNotNow: { explains = false }
            )
            .analyticsScreen("partner_contact_primer")
        }
    }

    private func change(_ isOn: Bool) {
        if isOn {
            explains = true
        } else {
            save {
                guard await !contact.unlink() else { return }
                bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)))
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
