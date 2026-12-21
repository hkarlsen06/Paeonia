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
        ViewThatFits(in: .vertical) {
            content(compact: false)
                .contentMargins(for: .container, edges: .horizontal)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)

            PaeoniaReadableScroll(maxWidth: PaeoniaSpacing.focusedContentWidth, fillsHeight: true) {
                content(compact: true)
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

    private func content(compact: Bool) -> some View {
        let header = compact
            ? AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space16))
        return VStack(spacing: 0) {
            Spacer(minLength: PaeoniaSpacing.space16)
            header {
                PaeoniaProfilePhotoAvatar(
                    mediaAssetID: partnerPhotoAssetID,
                    name: partnerName,
                    tint: .paeoniaPartner,
                    size: compact ? 48 : 72
                )
                .accessibilityHidden(true)

                Text(.callsContactPrimerTitle(partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(compact ? .leading : .center)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, compact ? PaeoniaSpacing.space16 : PaeoniaSpacing.space24)

            PaeoniaPointsCard(points: points, compact: compact)
            Spacer(minLength: compact ? PaeoniaSpacing.space16 : PaeoniaSpacing.space24)
            actions(compact: compact)
        }
        .padding(.bottom, PaeoniaSpacing.space12)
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

    private func actions(compact: Bool) -> some View {
        VStack(spacing: compact ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) {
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
