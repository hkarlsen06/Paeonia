import SwiftUI

/// Explains the partner in Contacts before iOS asks about contacts, from the You tab and once after a
/// call (`PartnerContactAsking`). Every answer looks the same, like the location primer's.
struct PartnerContactPrimerView: View {
    let partnerName: String
    let partnerPhotoAssetID: UUID?
    /// Adds Paeonia to the card the person has for the partner.
    let onPick: () -> Void
    /// Makes a new card.
    let onAdd: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        PaeoniaPrimerLayout(title: .callsContactPrimerTitle(partnerName), points: points) { compact in
            PaeoniaProfilePhotoAvatar(
                mediaAssetID: partnerPhotoAssetID,
                name: partnerName,
                tint: .paeoniaPartner,
                size: compact ? 48 : 72
            )
        } actions: {
            Button(action: onPick) {
                Text(.callsContactPrimerPick(partnerName))
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())

            Button(action: onAdd) {
                Text(.callsContactPrimerAdd)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            Button(action: onNotNow) {
                Text(.callsContactPrimerNotNow)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var points: [PaeoniaPoint] {
        [
            PaeoniaPoint(
                symbol: "phone.arrow.down.left.fill",
                title: .callsContactPrimerPhotoTitle,
                detail: .callsContactPrimerPhotoDetail(partnerName)
            ),
            PaeoniaPoint(
                symbol: "phone.fill",
                title: .callsContactPrimerCallTitle,
                detail: .callsContactPrimerCallDetail(partnerName)
            ),
            PaeoniaPoint(
                symbol: "lock.open.fill",
                title: .callsContactPrimerAccessTitle,
                detail: .callsContactPrimerAccessDetail
            ),
        ]
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            PartnerContactPrimerView(
                partnerName: "Robin", partnerPhotoAssetID: nil, onPick: {}, onAdd: {}, onNotNow: {})
        }
        .preferredColorScheme(.dark)
}
#endif
