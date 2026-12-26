import SwiftUI

struct MailPeople {
    let currentUserID: UUID?
    let partnerUserID: UUID?
    let partnerName: String
    /// After a report of a letter, which also leaves the relationship.
    var onReportedAndLeft: () -> Void = {}
}

extension View {
    /// Shows the Mail sheet while `mail.presentation` is set, and the page that hides a letter while
    /// `mail.isHidingLetter` is.
    func mailSheet(_ mail: MailViewModel, people: MailPeople) -> some View {
        modifier(MailSheetModifier(mail: mail, people: people))
    }

    /// Loads the signed-in person's letters, follows the cache for as long as the view lives,
    /// and keeps the couple current.
    func mailLifecycle(_ mail: MailViewModel, ownerUserID: UUID?, coupleID: UUID?) -> some View {
        task(id: ownerUserID) {
            await mail.configure(ownerUserID: ownerUserID, coupleID: coupleID)
            await mail.observeStoreChanges()
        }
        .task { await mail.observeUnlocks() }
        .onChange(of: coupleID) { _, coupleID in
            Task { await mail.updateCoupleID(coupleID) }
        }
    }
}

private struct MailSheetModifier: ViewModifier {
    @Bindable var mail: MailViewModel
    let people: MailPeople
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    func body(content: Content) -> some View {
        content.sheet(item: $mail.presentation) { _ in
            if let presentation = Binding($mail.presentation) {
                MailNavigation(mail: mail, people: people, presentation: presentation)
            }
        }
        .fullScreenCover(isPresented: $mail.isHidingLetter) {
            NavigationStack {
                HiddenLetterPage(
                    mail: mail, partnerName: people.partnerName,
                    onClose: { mail.isHidingLetter = false }, onHidden: { mail.isHidingLetter = false }
                )
            }
            .paeoniaBanner(bannerCenter)
            .mailNotices(mail, bannerCenter: bannerCenter, when: !mail.isSealingLetter)
        }
    }
}

/// The letter being written, on the page a hidden one has or in the composer. The stored draft can
/// arrive after the screen, and it is gone before the screen is, so a hidden letter keeps its page.
private struct MailWritingScreen: View {
    let mail: MailViewModel
    let partnerName: String

    @State private var isHidden: Bool

    init(mail: MailViewModel, partnerName: String) {
        self.mail = mail
        self.partnerName = partnerName
        _isHidden = State(initialValue: mail.composer.draft?.goodbye != nil)
    }

    var body: some View {
        if isHidden {
            HiddenLetterPage(
                mail: mail, partnerName: partnerName,
                onClose: { _ = mail.presentation?.path.popLast() },
                // The partner may sit beside the author, so no list comes up that shows the words.
                onHidden: {
                    mail.presentation?.tab = .received
                    mail.presentation?.path = []
                }
            )
        } else {
            MailComposerView(mail: mail, partnerName: partnerName)
                .onChange(of: mail.composer.draft?.goodbye != nil) { _, hides in
                    if hides { isHidden = true }
                }
        }
    }
}

private struct MailNavigation: View {
    let mail: MailViewModel
    let people: MailPeople
    @Binding var presentation: MailPresentation
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        NavigationStack(path: $presentation.path) {
            MailboxView(
                mail: mail,
                people: people,
                tab: $presentation.tab,
                onOpen: { presentation.path.append($0) }
            )
            .navigationDestination(for: MailRoute.self) { route in
                switch route {
                case let .reader(letterID):
                    MailReaderView(
                        mail: mail,
                        people: people,
                        letterID: letterID,
                        onCompose: { presentation.path.append(.composer) }
                    )
                case .composer:
                    MailWritingScreen(mail: mail, partnerName: people.partnerName)
                }
            }
        }
        // The stack owns the return to Sent. The draft can disappear in
        // the same update, including when the feed confirms an earlier send. The page of a
        // hidden letter leaves by itself, once its envelope is closed.
        .onChange(of: mail.composer.sentLetterID) { _, sent in
            guard sent != nil, !mail.composer.sentIsHidden, presentation.path.last == .composer else { return }
            presentation.tab = .sent
            presentation.path.removeAll()
        }
        .paeoniaBanner(bannerCenter)
        .mailNotices(mail, bannerCenter: bannerCenter, when: !mail.isSealingLetter)
    }
}

extension View {
    /// Shows `mail`'s notices in `bannerCenter`, the one waiting from before too.
    func mailNotices(
        _ mail: MailViewModel, bannerCenter: PaeoniaBannerCenter, when isShowing: Bool = true
    ) -> some View {
        onChange(of: isShowing ? mail.notice?.id : nil, initial: true) { _, id in
            guard let id, let error = mail.takeNotice(id) else { return }
            let message = error.message(hidesLetter: mail.composer.draft?.goodbye != nil)
            if error.isNews {
                bannerCenter.show(.info(message: message, timing: .untilDismissed))
                return
            }
            let banner = PaeoniaBannerContent.error(message: message, timing: error.bannerTiming)
            switch error {
            case .openOffline, .openFailed, .letterGone, .deleteOffline, .deleteFailed, .unsendFailed,
                 .loadOffline, .loadFailed:
                bannerCenter.show(banner)
            default:
                if mail.composer.draft != nil { bannerCenter.show(banner, for: .mailComposer) }
            }
        }
        // The feed can confirm a send after the composer has closed.
        .onChange(of: mail.composer.draft == nil, initial: true) { _, hasNoDraft in
            if hasNoDraft { bannerCenter.dismiss(for: .mailComposer) }
        }
    }
}

private extension MailError {
    @MainActor
    var bannerTiming: PaeoniaBannerTiming {
        switch self {
        case .sendOffline, .openOffline, .deleteOffline, .loadOffline, .changeOffline: .untilOnline
        case .changeUnconfirmedOffline: .offlineThen(MailError.changeUnconfirmed.message)
        default: .standard
        }
    }
}
