import SwiftUI

/// Explains the partner's card in Contacts before iOS asks about contacts, from More and once
/// after a call. Both answers look the same, like the location primer's.
struct PartnerContactPrimerView: View {
    let partnerName: String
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
                PaeoniaSymbolBadge(systemName: "person.crop.circle.fill")

                Text(.callsContactPrimerTitle(partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            PaeoniaPointsCard(points: points)

            Text(.callsContactPrimerFootnote)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextTertiary)
                .multilineTextAlignment(.center)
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
                symbol: "arrow.triangle.2.circlepath",
                title: .callsContactPrimerUpdatesTitle,
                detail: .callsContactPrimerUpdatesDetail
            ),
        ]
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button(action: onAdd) {
                Text(.callsContactPrimerAdd)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            Button(action: onNotNow) {
                Text(.callsContactPrimerNotNow)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }
}

/// Adds the partner's card and says how it went.
@MainActor
enum PartnerContactAdding {
    static func add(_ partner: PartnerContact.Partner, banners: PaeoniaBannerCenter) async {
        switch await PartnerContact.shared.link(partner) {
        case .linked:
            banners.show(.info(message: String(localized: .callsContactAdded(partner.name)), systemImage: "checkmark"))
        case .noAccess:
            banners.show(.error(message: String(localized: .callsContactNoAccess)))
        case .failed:
            banners.show(.error(message: String(localized: .commonActionFailedMessage)))
        }
    }
}

/// Keeps the partner's card in line with a new nickname or photo, forgets a card the person deleted
/// in Contacts when they come back, and shows the question after a call
/// (`PartnerContact.offerAfterCall`) over the tabs.
struct PartnerContactFollowing: ViewModifier {
    /// Nil while there is no partner, and the question then waits.
    let partner: PartnerContact.Partner?

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.scenePhase) private var scenePhase
    private var contact = PartnerContact.shared

    init(partner: PartnerContact.Partner?) {
        self.partner = partner
    }

    func body(content: Content) -> some View {
        content
        .task(id: scenePhase == .active ? partner : nil) {
            guard let partner, scenePhase == .active else { return }
            await contact.sync(partner)
        }
        .sheet(isPresented: isPresented) {
            if let partner {
                PartnerContactPrimerView(
                    partnerName: partner.name,
                    onAdd: {
                        contact.answerOffer()
                        Task { await PartnerContactAdding.add(partner, banners: bannerCenter) }
                    },
                    onNotNow: { contact.answerOffer() }
                )
                .analyticsScreen("partner_contact_primer_after_call")
            }
        }
    }

    /// The sheet cannot be swiped away, so only the system closes it, and the question then stays due
    /// for the next call.
    private var isPresented: Binding<Bool> {
        Binding(
            get: { contact.offerIsDue && partner != nil },
            set: { if !$0 { contact.offerIsDue = false } }
        )
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            PartnerContactPrimerView(partnerName: "Robin", onAdd: {}, onNotNow: {})
        }
        .preferredColorScheme(.dark)
}
#endif
