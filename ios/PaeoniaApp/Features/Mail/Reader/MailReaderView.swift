import SwiftUI

/// One letter. A letter that waits to be opened shows as a sealed envelope. Tapping it folds
/// the flap back, opens the letter on the server, and the paper rises out of the pocket and
/// grows into the letter page's card while the envelope drops away.
struct MailReaderView: View {
    let mail: MailViewModel
    let people: MailPeople
    let letterID: UUID
    let onWriteBack: () -> Void
    let onEdit: () -> Void

    private static let envelopeWidth: CGFloat = 260
    /// The paper in the pocket, and how far its center sits above the envelope's once it is out.
    /// That high, its lower corners clear the pocket's rim, so all of it shows before it grows.
    private static let paperSize = CGSize(width: envelopeWidth * 0.55, height: envelopeWidth * 0.45)
    private static let paperOutRise = envelopeWidth * 0.34
    nonisolated private static let space = "mailReader"

    @State private var opening = DailyPromptEnvelopeOpening.closed
    /// The envelope stays up while it opens, so the letter rises out of it before the page shows.
    @State private var isOpeningEnvelope = false
    /// The paper is growing from the envelope into the page's card. Set while the page is
    /// still hidden, and cleared once the page covers it.
    @State private var unfolding: (from: CGRect, to: CGRect)?
    /// Where the envelope and the page's card sit, in `space`, so the paper knows where to grow.
    @State private var envelopeFrame = CGRect.zero
    @State private var cardFrame = CGRect.zero
    @State private var reportTarget: PrivacyReportTarget?
    @State private var isConfirmingUnsend = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let letter = mail.letter(id: letterID) {
                ScrollView {
                    content(letter)
                        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                        .paeoniaReadableWidth(PaeoniaSpacing.readableContentWidth)
                }
                .scrollDisabled(showsEnvelope(letter))
                .toolbar {
                    if letter.recipientUserID == people.currentUserID, letter.state == .opened {
                        ToolbarItem(placement: .primaryAction) { reportMenu(letter) }
                    }
                }
            } else {
                PaeoniaEmptyStateView(title: .mailErrorLetterGone, systemImage: "envelope.open") {
                    Button {
                        dismiss()
                    } label: {
                        Text(.mailReaderBackToMailbox)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .accessibilityIdentifier("mail.reader.back")
                }
                .padding(PaeoniaSpacing.screenHorizontalPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paeoniaBackgroundPrimary)
        .navigationBarTitleDisplayMode(.inline)
        .alert(Text(.mailDeleteSealedTitle), isPresented: $isConfirmingUnsend) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                Task { await unsend() }
            } label: {
                Text(.mailDeleteSealedAction)
            }
        } message: {
            Text(.mailDeleteSealedMessage(people.partnerName))
        }
        .navigationDestination(item: $reportTarget) { target in
            if let partnerUserID = people.partnerUserID {
                ReportAndLeaveView(
                    partnerUserID: partnerUserID,
                    partnerName: people.partnerName,
                    reportTarget: target,
                    onReportedAndLeft: people.onReportedAndLeft
                )
            }
        }
    }

    private func showsEnvelope(_ letter: Letter) -> Bool {
        letter.body == nil || isOpeningEnvelope
    }

    /// The page is laid out, hidden, under the envelope as soon as the letter has its words,
    /// so the paper can grow into its card's place before it shows.
    private func content(_ letter: Letter) -> some View {
        let showsEnvelope = showsEnvelope(letter)
        return ZStack(alignment: .top) {
            if showsEnvelope || unfolding != nil {
                sealed(letter)
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.vertical, alignment: .center)
                    .overlay(alignment: .topLeading) {
                        if let unfolding {
                            Color.clear
                                .transition(MailUnfoldingPaper.transition(from: unfolding.from, to: unfolding.to))
                        }
                    }
            }
            if letter.body != nil {
                // In the middle of the screen when it fits, like the envelope, and from the top when it is longer.
                ZStack {
                    Color.clear
                        .containerRelativeFrame(.vertical)
                    page(letter)
                }
                .opacity(showsEnvelope ? 0 : 1)
                .allowsHitTesting(!showsEnvelope)
                .accessibilityHidden(showsEnvelope)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    private func page(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.sectionSpacing) {
            MailLetterPage(letter: letter, people: people)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { cardFrame = $0 }
            if letter.recipientUserID == people.currentUserID {
                Button(action: onWriteBack) {
                    Text(.mailReaderWriteBack)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("mail.reader.writeBack")
            } else if letter.state == .sealed {
                sealedActions(letter)
            }
        }
        .padding(.vertical, PaeoniaSpacing.screenTopSpacing)
    }

    private func sealedActions(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                if mail.change(letter) { onEdit() }
            } label: {
                Text(.mailChangeTitle)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("mail.reader.change")
            Button(role: .destructive) {
                isConfirmingUnsend = true
            } label: {
                Text(.mailDeleteSealedAction)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("mail.reader.unsend")
        }
    }

    private func unsend() async {
        guard let letter = mail.letter(id: letterID), await mail.delete(letter) else { return }
        dismiss()
    }

    private func reportMenu(_ letter: Letter) -> some View {
        Menu {
            Button(role: .destructive) {
                reportTarget = .letter(letterID: letter.id)
            } label: {
                Label {
                    Text(.mailReaderReport)
                } icon: {
                    Image(systemName: "exclamationmark.bubble")
                }
            }
        } label: {
            Label {
                Text(.mailReaderMore)
            } icon: {
                Image(systemName: "ellipsis")
            }
        }
    }

    /// The envelope sits in the middle of the screen with the name just above it. A hidden copy
    /// of the name below keeps it there. The open flap folds back over the name, so the name
    /// fades as the flap starts to move, and the letter page shows it again.
    private func sealed(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            sealedTitle
                .opacity(opening == .closed ? 1 : 0)
            Button {
                Task { await open(letter) }
            } label: {
                envelope
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(mail.openingLetterID != nil)
            .accessibilityLabel(Text(.mailReaderOpenAction))
            .accessibilityIdentifier("mail.reader.envelope")
            // Drops away while its paper grows into the page.
            .offset(y: unfolding == nil ? 0 : Self.envelopeWidth * 0.2)
            .opacity(unfolding == nil ? 1 : 0)
            sealedTitle
                .hidden()
        }
    }

    private var sealedTitle: some View {
        Text(.mailReaderFrom(people.partnerName))
            .font(PaeoniaTypography.title)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
    }

    /// The seal comes off as the flap starts to fold back.
    private var envelope: some View {
        PaeoniaEnvelope(width: Self.envelopeWidth, isOpen: opening != .closed, isFlapBehind: opening == .letterOut) {
            PaeoniaEnvelopeLetter(width: Self.paperSize.width, height: Self.paperSize.height)
                .offset(y: opening == .letterOut ? -Self.paperOutRise : Self.envelopeWidth * 0.07)
                // The growing paper takes its place.
                .opacity(unfolding == nil ? 1 : 0)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { envelopeFrame = $0 }
        .overlay(alignment: .topLeading) {
                Image(.homeWaxSealPink)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: Self.envelopeWidth * 0.27)
                    .position(Self.sealCenter)
                    .scaleEffect(opening == .closed ? 1 : 1.3)
                    .opacity(opening == .closed ? 1 : 0)
            }
            .modifier(MailEnvelopeTapHint(
                isActive: opening == .closed && mail.openingLetterID == nil,
                target: Self.sealCenter
            ))
    }

    private static let sealCenter = CGPoint(
        x: envelopeWidth * 0.495,
        y: envelopeWidth / PaeoniaEnvelopeLayer.aspect * 0.614
    )

    private func open(_ letter: Letter) async {
        isOpeningEnvelope = true
        withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 0.45)) { opening = .flapOpening }
        let opened = await mail.open(letter)
        guard opened != nil else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 0.3)) { opening = .closed }
            isOpeningEnvelope = false
            return
        }
        PaeoniaHaptics.giftUnwrapped()
        guard !reduceMotion else {
            opening = .letterOut
            withAnimation(PaeoniaMotion.stateChange) { isOpeningEnvelope = false }
            return
        }
        // The paper slides up out of the pocket, then grows into the page.
        GameSound.slide.play()
        withAnimation(PaeoniaMotion.standardCurve(duration: 0.45)) { opening = .letterOut }
        try? await Task.sleep(for: .milliseconds(550))
        await unfold()
    }

    /// The paper grows from the pocket into the page's card, and the page fades in on top of it.
    private func unfold() async {
        guard cardFrame != .zero else {
            withAnimation(PaeoniaMotion.stateChange) { isOpeningEnvelope = false }
            return
        }
        let paper = CGRect(
            x: envelopeFrame.midX - Self.paperSize.width / 2,
            y: envelopeFrame.midY - Self.paperOutRise - Self.paperSize.height / 2,
            width: Self.paperSize.width,
            height: Self.paperSize.height
        )
        withAnimation(.spring(duration: 0.6, bounce: 0.1)) { unfolding = (paper, cardFrame) }
        try? await Task.sleep(for: .milliseconds(300))
        withAnimation(PaeoniaMotion.easeOut(duration: 0.25)) { isOpeningEnvelope = false }
        try? await Task.sleep(for: .milliseconds(250))
        unfolding = nil
    }
}

/// The letter itself: its card, who it is from or to, the note and the photo.
struct MailLetterPage: View {
    let letter: Letter
    let people: MailPeople

    @ScaledMetric(relativeTo: .title) private var artWidth: CGFloat = 96
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            header
            if let body = letter.body {
                Text(verbatim: body)
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("mail.reader.body")
            }
            if let mediaAssetID = letter.mediaAssetID {
                MailLetterPhoto(mediaAssetID: mediaAssetID)
            }
            if isOwn, let status = sentStatus {
                Text(verbatim: status)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .background(
            RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                .fill(Color.paeoniaBackgroundSecondary)
        )
    }

    /// Side by side, or stacked at the accessibility text sizes so the name keeps its width.
    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        return layout {
            if let templateKey = letter.templateKey {
                Image(LetterTemplate(templateKey).art)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: min(artWidth, 160), height: min(artWidth, 160))
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(isOwn ? .mailReaderTo(people.partnerName) : .mailReaderFrom(people.partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let createdAt = letter.createdAt {
                    Text(.mailReaderWritten(createdAt.formatted(date: .long, time: .shortened)))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
    }

    private var isOwn: Bool {
        letter.authorUserID == people.currentUserID
    }

    private var sentStatus: String? {
        switch letter.state {
        case .sealed:
            letter.deliverAt.map { date in
                let when = date.formatted(.dateTime.weekday(.wide).day().month().hour().minute())
                return String(localized: .mailStatusArrives(when))
            } ?? String(localized: .mailStatusWaitsForMeeting)
        case .delivered:
            String(localized: .mailStatusDelivered)
        case .opened:
            String(localized: .mailStatusOpened(people.partnerName))
        }
    }
}
