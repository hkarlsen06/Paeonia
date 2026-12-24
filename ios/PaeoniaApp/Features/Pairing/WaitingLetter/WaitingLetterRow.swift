import SwiftUI

/// What the invite screen remembers about the letter. It belongs to the screen, since the row moves
/// when VoiceOver or very large text comes on, and the paper must not close with it.
@Observable
final class WaitingLetterInvitation {
    /// The invitation has been shared, or the person came back to it, so the waiting has begun.
    /// Before that the screen has one job.
    var isOffered = false
    fileprivate var isWriting = false
    fileprivate var completion: InviterFirstDayModel.Completion?
    @ObservationIgnored private var countAtOpening = 0

    fileprivate func open(_ letter: WaitingLetterModel) {
        countAtOpening = letter.sentenceCount
        isOffered = true
        isWriting = true
    }

    fileprivate func closed(_ letter: WaitingLetterModel) {
        if letter.sentenceCount > countAtOpening { completion = .init() }
    }
}

/// The invite screen's way to the letter: a card with the beginning of the next sentence, and how
/// much is in the envelope above it. It is never marked as done, so nothing here looks like the end
/// of inviting. It pops with hearts when a sentence was added, as the question above it does when
/// answered.
struct WaitingLetterRow: View {
    let letter: WaitingLetterModel
    let invitation: WaitingLetterInvitation
    let zoom: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inviterTaskOpenChanged) private var taskOpenChanged

    fileprivate static let zoomID = "inviter.waitingLetter"

    var body: some View {
        InviterFirstDayRow(
            overline: overline,
            title: title,
            titleFont: PaeoniaTypography.collectionTitle,
            subtitle: nil,
            isDone: false,
            completion: invitation.completion
        ) {
            invitation.open(letter)
            taskOpenChanged(.letter)
        } leading: {
            WaitingLetterRowIcon(slips: letter.sentenceCount)
        } trailing: {
            InviterFirstDayCheck(isDone: false)
        }
        .zoomSource(Self.zoomID, in: reduceMotion ? nil : zoom, cornerRadius: PaeoniaRadius.radius16)
        .accessibilityIdentifier("inviter.waitingLetter")
        .screenEntrance(order: 2, isReady: letter.isReady)
    }

    private var overline: LocalizedStringResource {
        switch letter.sentenceCount {
        case 0: .waitingLetterRowTitle
        case 1: .waitingLetterRowTitleOne
        default: .waitingLetterRowTitleMany(letter.sentenceCount)
        }
    }

    private var title: LocalizedStringResource {
        if letter.isFull { return .waitingLetterRowFull }
        return letter.beginning.map { .waitingLetterRowStart($0) } ?? .waitingLetterRowOwn
    }
}

extension View {
    /// The paper that `WaitingLetterRow` opens, on the invite screen itself.
    func waitingLetterPaper(
        _ letter: WaitingLetterModel?, _ invitation: WaitingLetterInvitation, zoom: Namespace.ID
    ) -> some View {
        modifier(WaitingLetterPaperCover(letter: letter, invitation: invitation, zoom: zoom))
    }
}

private struct WaitingLetterPaperCover: ViewModifier {
    let letter: WaitingLetterModel?
    @Bindable var invitation: WaitingLetterInvitation
    let zoom: Namespace.ID

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inviterTaskOpenChanged) private var taskOpenChanged
    @Environment(\.inviterTaskJoiner) private var joiner

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $invitation.isWriting, onDismiss: closed) {
            if let letter {
                WaitingLetterWritingView(letter: letter, joiner: joiner) { invitation.isWriting = false }
                    .zoomTransition(WaitingLetterRow.zoomID, in: zoom, enabled: !reduceMotion)
                    .environment(bannerCenter)
                    .paeoniaBanner(bannerCenter)
            }
        }
    }

    private func closed() {
        taskOpenChanged(nil)
        if let letter { invitation.closed(letter) }
    }
}

/// The envelope on the row's plum tile, with a slip for each sentence.
private struct WaitingLetterRowIcon: View {
    let slips: Int

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        let side = min(size, 56)
        WaitingLetterEnvelope(width: side * 0.72, slips: slips)
            .offset(y: WaitingLetterEnvelope.rise(in: side * 0.72) / 2)
            .frame(width: side, height: side)
            .background(
                .paeoniaAccentWell,
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
