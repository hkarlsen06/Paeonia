import SwiftUI

/// The quiet row on the visit card about a hidden letter. While the partners are together it offers
/// to hide one, and both of them read the same. After the visit it says when this person's letter
/// arrives, with a way to stop it.
struct HomeGoodbyeRow: View {
    let line: HomeGoodbyeLine
    let visits: VisitsViewModel
    let mail: MailViewModel
    let partnerName: String

    @State private var isConfirmingUnsend = false
    /// Another letter is half written, and there is room for one.
    @State private var isAskingAboutOther = false

    var body: some View {
        switch line {
        case let .offer(goodbye):
            offer(goodbye)
                .alert(Text(.goodbyeOtherTitle), isPresented: $isAskingAboutOther) {
                    Button(role: .cancel) {} label: { Text(.commonCancel) }
                    Button { mail.openDraft() } label: { Text(.goodbyeOtherOpen) }
                } message: {
                    Text(.goodbyeOtherMessage)
                }
        case let .waits(letter, arrives):
            waits(letter, arrives: arrives)
                .alert(Text(.mailDeleteSealedTitle), isPresented: $isConfirmingUnsend) {
                    Button(role: .cancel) {} label: { Text(.commonCancel) }
                    Button(role: .destructive) {
                        Task { _ = await mail.delete(letter, unsending: true) }
                    } label: {
                        Text(.mailDeleteSealedAction)
                    }
                } message: {
                    Text(.mailDeleteSealedMessage(partnerName))
                }
        }
    }

    private func offer(_ goodbye: LetterGoodbye) -> some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Button {
                Task { isAskingAboutOther = await !mail.hideLetter(after: goodbye) }
            } label: {
                label(icon: "envelope", Text(.goodbyeCardOffer(partnerName))) { detail(.goodbyeCardOfferWhen) }
            }
            .accessibilityIdentifier("home.goodbye.hide")
            Button {
                Task { await visits.updateGoodbyeNotes { $0.closedVisitIDs = goodbye.visitIDs } }
            } label: {
                Image(systemName: "xmark")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(.goodbyeCardClose))
            .accessibilityIdentifier("home.goodbye.close")
        }
        .buttonStyle(.paeoniaPressableRow)
    }

    private func waits(_ letter: Letter, arrives: Date) -> some View {
        Button { mail.present(MailPresentation(path: [.reader(letter.id)], tab: .sent)) } label: {
            // The second line keeps the room for Unsend, which lies over it.
            label(
                icon: "envelope.fill",
                Text(.goodbyeCardWaits(arrives.goodbyeDayName(), arrives.goodbyeTime())).monospacedDigit()
            ) {
                detail(.mailDeleteSealedAction).hidden()
            }
        }
        .accessibilityIdentifier("home.goodbye.letter")
        .overlay(alignment: .bottomLeading) {
            Button { isConfirmingUnsend = true } label: {
                detail(.mailDeleteSealedAction)
                    .padding(.vertical, Self.unsendReach)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.goodbye.unsend")
            // As tall as other buttons, without moving the lines apart.
            .padding(.vertical, -Self.unsendReach)
            .padding(.leading, Self.textInset)
        }
        .buttonStyle(.paeoniaPressableRow)
    }

    private static let unsendReach: CGFloat = 13
    /// Where the words start, past the icon.
    private static let textInset = 32 + PaeoniaSpacing.space12

    private func label(icon: String, _ title: Text, @ViewBuilder detail: () -> some View) -> some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            HomeCardIcon(systemName: icon)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                title
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                detail()
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .paeoniaTapTarget()
    }

    private func detail(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.paeoniaTextSecondary)
    }
}

extension EnvironmentValues {
    /// Whether the partner has location sharing on, paused or not. Nil until it is read.
    @Entry var partnerSharesLocation: Bool?
}

extension View {
    /// Keeps what this phone remembers about hidden letters up to date with what the page sent, and
    /// tells Mail which goodbye that letter waits for. `isApart` says that no visit holds today and
    /// the two phones are not near each other.
    func followsHiddenLetters(visits: VisitsViewModel?, mail: MailViewModel?, isApart: Bool) -> some View {
        modifier(FollowsHiddenLetters(visits: visits, mail: mail, isApart: isApart))
    }
}

private struct FollowsHiddenLetters: ViewModifier {
    let visits: VisitsViewModel?
    let mail: MailViewModel?
    let isApart: Bool

    @Environment(PartnerStatusModel.self) private var partnerStatus: PartnerStatusModel?
    @Environment(\.partnerSharesLocation) private var partnerSharesLocation

    private var partnerZoneToKeep: String? {
        visits?.partnerZoneToKeep(
            partnerStatus?.reading?.partnerTimeZoneID, sharesLocation: partnerSharesLocation, isApart: isApart
        )
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: partnerZoneToKeep, initial: true) { _, zoneID in
                guard let visits, visits.goodbyeNotes.partnerZoneID != zoneID else { return }
                Task { await visits.updateGoodbyeNotes { $0.partnerZoneID = zoneID } }
            }
            .onChange(of: visits?.goodbyeNotes.partnerZoneID, initial: true) { _, zoneID in
                mail?.partnerZoneID = zoneID
            }
            // A letter can also turn out to be sent at launch, before the notes are read.
            .onChange(of: visits?.hasLoaded == true ? mail?.composer.sentGoodbye : nil, initial: true) { _, sent in
                guard sent != nil, let visits, let sent = mail?.composer.takeSentGoodbye() else { return }
                Task { await visits.updateGoodbyeNotes { $0.follow(sent) } }
            }
            // From Us or from the letter in Sent.
            .onChange(of: mail?.unsentLetterID) { _, letterID in
                guard let letterID, let visits else { return }
                Task { await visits.updateGoodbyeNotes { $0.forgetLetter(letterID) } }
            }
            .onChange(of: visits?.goodbyeNotes.letter, initial: true) { _, letter in
                mail?.goodbyeLetter = letter
            }
    }
}
