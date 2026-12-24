import SwiftUI

/// The invite screen's way to the letter: a card that says how much is in the envelope and which
/// sentence is next. It is never marked as done, so nothing here looks like the end of inviting.
/// It pops with hearts when a sentence was added, as the question above it does when answered.
struct WaitingLetterRow: View {
    let letter: WaitingLetterModel

    @State private var isWriting = false
    @State private var countAtOpening = 0
    @State private var completion: InviterFirstDayModel.Completion?
    @Namespace private var zoom
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inviterTaskOpenChanged) private var taskOpenChanged

    private static let zoomID = "inviter.waitingLetter"

    var body: some View {
        InviterFirstDayRow(
            title: title,
            subtitle: subtitle,
            isDone: false,
            completion: completion,
            action: open
        ) {
            WaitingLetterRowIcon(slips: letter.sentenceCount)
        } trailing: {
            InviterFirstDayCheck(isDone: false)
        }
        .zoomSource(Self.zoomID, in: reduceMotion ? nil : zoom, cornerRadius: PaeoniaRadius.radius16)
        .accessibilityIdentifier("inviter.waitingLetter")
        .screenEntrance(order: 2, isReady: letter.isReady)
        .fullScreenCover(isPresented: $isWriting, onDismiss: closed) {
            WaitingLetterWritingView(letter: letter) { isWriting = false }
                .zoomTransition(Self.zoomID, in: zoom, enabled: !reduceMotion)
                .environment(bannerCenter)
                .paeoniaBanner(bannerCenter)
        }
    }

    private var title: LocalizedStringResource {
        switch letter.sentenceCount {
        case 0: .waitingLetterRowTitle
        case 1: .waitingLetterRowTitleOne
        default: .waitingLetterRowTitleMany(letter.sentenceCount)
        }
    }

    private var subtitle: LocalizedStringResource {
        if letter.isFull { return .waitingLetterRowFull }
        return letter.beginning.map { .waitingLetterRowStart($0) } ?? .waitingLetterRowOwn
    }

    private func open() {
        countAtOpening = letter.sentenceCount
        isWriting = true
        taskOpenChanged(true)
    }

    private func closed() {
        taskOpenChanged(false)
        if letter.sentenceCount > countAtOpening { completion = .init() }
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
