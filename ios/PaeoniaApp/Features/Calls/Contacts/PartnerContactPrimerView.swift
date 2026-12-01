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
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: PaeoniaSpacing.space24) {
                    Spacer(minLength: PaeoniaSpacing.space24)
                    message
                    Spacer(minLength: PaeoniaSpacing.space32)
                    actions
                }
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                .padding(.vertical, PaeoniaSpacing.space24)
                .frame(minHeight: proxy.size.height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var message: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            VStack(spacing: PaeoniaSpacing.space16) {
                PaeoniaProfilePhotoAvatar(
                    mediaAssetID: partnerPhotoAssetID, name: partnerName, tint: .paeoniaPartnerTwo, size: 72)
                    .accessibilityHidden(true)

                Text(.callsContactPrimerTitle(partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            PaeoniaPointsCard(points: points)
        }
        .fixedSize(horizontal: false, vertical: true)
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

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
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
