import SwiftUI

/// The explanation of the partner in Contacts and what its answers do: pick the card the person has
/// for the partner, make a new one, or not now. The You tab and the question after a call both use it.
struct PartnerContactAsking: ViewModifier {
    @Binding var isPresented: Bool
    /// Nil while there is no partner, and nothing shows.
    let partner: PartnerContact.Partner?
    let analyticsScreen: String
    /// Any answer, "Not now" included.
    var onAnswer: () -> Void = {}

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.openURL) private var openURL
    @State private var next: Next?
    @State private var findsCard = false
    @State private var needsFullAccess = false
    @State private var cardIsProtected = false

    private enum Next {
        case pickCard
        case makeCard
    }

    func body(content: Content) -> some View {
        alerts(on: content
            // The next step waits for the sheet to go, because iOS shows its own sheets for it.
            .sheet(isPresented: showsExplanation, onDismiss: runNext) {
                if let partner {
                    PartnerContactPrimerView(
                        partnerName: partner.name,
                        partnerPhotoAssetID: partner.photoAssetID,
                        onPick: { answer(.pickCard) },
                        onAdd: { answer(.makeCard) },
                        onNotNow: { answer(nil) }
                    )
                    .analyticsScreen(analyticsScreen)
                }
            }
            .sheet(isPresented: $findsCard) {
                if let partner {
                    PartnerContactFinder(
                        partnerName: partner.name,
                        onPick: { identifier in
                            findsCard = false
                            addPaeonia(toCard: identifier)
                        },
                        onCancel: { findsCard = false }
                    )
                }
            })
    }

    private func alerts(on content: some View) -> some View {
        content
        .alert(Text(.callsContactFullAccessTitle), isPresented: $needsFullAccess) {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text(.callsContactFullAccessOpenSettings)
            }
            Button {
                makeCard()
            } label: {
                Text(.callsContactPrimerAdd)
            }
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(.callsContactFullAccessMessage(partner?.name ?? ""))
        }
        // The message says how to merge the two cards before Contacts opens, since the app can say
        // nothing once it has.
        .alert(Text(.callsContactProtectedTitle), isPresented: $cardIsProtected) {
            Button {
                makeCard(thenOpenContacts: true)
            } label: {
                Text(.callsContactProtectedLink)
            }
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(.callsContactProtectedMessage(partner?.name ?? ""))
        }
    }

    private var showsExplanation: Binding<Bool> {
        Binding(get: { isPresented && partner != nil }, set: { isPresented = $0 })
    }

    private func answer(_ next: Next?) {
        onAnswer()
        self.next = next
        isPresented = false
    }

    private func runNext() {
        guard partner != nil, let next else { return }
        self.next = nil
        Task {
            switch next {
            case .makeCard:
                makeCard()
            case .pickCard:
                await pickCard()
            }
        }
    }

    private func makeCard(thenOpenContacts opensContacts: Bool = false) {
        guard let partner else { return }
        Task {
            let result = await PartnerContact.shared.link(partner)
            report(result, for: partner)
            if opensContacts, result == .linked { openContacts() }
        }
    }

    /// The Contacts app has no documented link, so this tries the two names iOS has answered to.
    private func openContacts() {
        guard let contacts = URL(string: "contacts://"), let addressBook = URL(string: "addressbook://") else { return }
        openURL(contacts) { opened in
            if !opened { openURL(addressBook) }
        }
    }

    /// The person's own contact can change only with full access, so with limited access the
    /// person learns why and can open Settings or make a new contact instead.
    private func pickCard() async {
        guard await PartnerContactCard.requestAccess() else {
            report(.noAccess, for: partner)
            return
        }
        if PartnerContactCard.hasFullAccess {
            findsCard = true
        } else {
            needsFullAccess = true
        }
    }

    private func addPaeonia(toCard identifier: String?) {
        guard let identifier, let partner else { return }
        Task { report(await PartnerContact.shared.link(partner, toCard: identifier), for: partner) }
    }

    private func report(_ result: PartnerContact.LinkResult, for partner: PartnerContact.Partner?) {
        switch result {
        case .linked:
            let name = partner?.name ?? ""
            bannerCenter.show(
                .info(message: String(localized: .callsContactAdded(name)), systemImage: "checkmark"),
                for: .partnerContent
            )
        case .noAccess:
            bannerCenter.show(.error(message: String(localized: .callsContactNoAccess)), for: .partnerContactAccess)
        case .protectedCard:
            cardIsProtected = true
        case .failed:
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)))
        }
    }
}

/// Keeps the partner's card in line with a new nickname or photo, forgets a card the person deleted
/// in Contacts when they come back, and shows the question after a call
/// (`PartnerContact.offerAfterCall`) over the tabs.
struct PartnerContactFollowing: ViewModifier {
    /// Nil while there is no partner, and the question then waits.
    let partner: PartnerContact.Partner?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    private var contact = PartnerContact.shared

    init(partner: PartnerContact.Partner?) {
        self.partner = partner
    }

    func body(content: Content) -> some View {
        content
        .task(id: scenePhase == .active ? partner : nil) {
            guard let partner, scenePhase == .active else { return }
            if PartnerContactCard.accessIsGranted { bannerCenter.dismiss(for: .partnerContactAccess) }
            await contact.sync(partner)
        }
        // The sheet cannot be swiped away, so only the system closes it unanswered, and the
        // question then stays due for the next call.
        .modifier(PartnerContactAsking(
            isPresented: Binding(get: { contact.offerIsDue }, set: { contact.offerIsDue = $0 }),
            partner: partner,
            analyticsScreen: "partner_contact_primer_after_call",
            onAnswer: { contact.answerOffer() }
        ))
    }
}
