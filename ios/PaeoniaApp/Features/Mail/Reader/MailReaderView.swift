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
    /// Closing the reader cancels the reveal. The request still finishes and updates the mailbox.
    @State private var openRequest: Task<Letter?, Never>?
    /// The paper is growing from the envelope into the page's card. Set while the page is
    /// still hidden, and cleared once the page covers it.
    @State private var unfolding: (from: CGRect, to: CGRect)?
    /// Where the envelope and the page's card sit, in `space`, so the paper knows where to grow.
    @State private var envelopeFrame = CGRect.zero
    @State private var cardFrame = CGRect.zero
    @State private var reportTarget: PrivacyReportTarget?
    @State private var isConfirmingUnsend = false
    /// VoiceOver goes to the letter once it is out, because the envelope it was on is gone.
    @AccessibilityFocusState(for: .voiceOver) private var isLetterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let letter = mail.letter(id: letterID) {
                PaeoniaReadableScroll {
                    content(letter)
                }
                .scrollDisabled(openRequest != nil)
                .scrollBounceBehavior(.basedOnSize)
                .toolbar {
                    if letter.recipientUserID == people.currentUserID, letter.state == .opened, !showsEnvelope(letter) {
                        ToolbarItem(placement: .primaryAction) { reportMenu(letter) }
                    }
                }
            } else {
                PaeoniaScreenScroll {
                    PaeoniaEmptyStateView(title: .mailErrorLetterGone, systemImage: "envelope.open") {
                        Button {
                            dismiss()
                        } label: {
                            Text(.mailReaderBackToMailbox)
                        }
                        .buttonStyle(PaeoniaPrimaryButtonStyle())
                        .accessibilityIdentifier("mail.reader.back")
                    }
                    .contentMargins(for: .container, edges: .horizontal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paeoniaBackgroundPrimary)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: openRequest) {
            if let openRequest { await reveal(openRequest) }
        }
        .onChange(of: reduceMotion) { _, reduced in if reduced { settle() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { settle() } }
        .onDisappear(perform: settle)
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
        (letter.body == nil && letter.unreadable != true) || openRequest != nil
    }

    /// The page is laid out, hidden, under the envelope as soon as the letter has its words,
    /// so the paper can grow into its card's place before it shows.
    private func content(_ letter: Letter) -> some View {
        let showsEnvelope = showsEnvelope(letter)
        return ZStack(alignment: .top) {
            if showsEnvelope || unfolding != nil {
                ZStack {
                    Color.clear.containerRelativeFrame(.vertical)
                    sealed(letter)
                }
                .allowsHitTesting(showsEnvelope)
                .accessibilityHidden(true, isEnabled: !showsEnvelope)
                .overlay(alignment: .topLeading) {
                    if let unfolding {
                        Color.clear
                            .transition(MailUnfoldingPaper.transition(from: unfolding.from, to: unfolding.to))
                    }
                }
            }
            if letter.body != nil || letter.unreadable == true {
                // In the middle of the screen when it fits, like the envelope, and from the top when it is longer.
                ZStack {
                    Color.clear
                        .containerRelativeFrame(.vertical)
                    page(letter)
                }
                .opacity(showsEnvelope ? 0 : 1)
                .allowsHitTesting(!showsEnvelope)
                .accessibilityHidden(true, isEnabled: showsEnvelope)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    private func page(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.sectionSpacing) {
            MailLetterPage(letter: letter, people: people, isFocused: $isLetterFocused)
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
            if letter.unreadable != true {
                Button {
                    if mail.change(letter) { onEdit() }
                } label: {
                    Text(.mailChangeTitle)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("mail.reader.change")
            }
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
                reportTarget = .letter(
                    letterID: letter.id,
                    sentAt: letter.createdAt ?? letter.deliveredAt,
                    hasMedia: letter.mediaAssetID != nil
                )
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
                open(letter)
            } label: {
                envelope
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableCard)
            .disabled(openRequest != nil || mail.openingLetterID != nil)
            .accessibilityLabel(Text(.mailReaderOpenAction))
            .accessibilityValue(openRequest == nil ? "" : String(localized: .commonLoading))
            .accessibilityIdentifier("mail.reader.envelope")
            // Drops away while its paper grows into the page.
            .offset(y: unfolding == nil ? 0 : Self.envelopeWidth * 0.2)
            .opacity(unfolding == nil ? 1 : 0)
            ZStack {
                sealedTitle.hidden()
                if opening == .flapOpening {
                    PaeoniaLoadingState { ProgressView() }
                } else if reduceMotion, opening == .closed {
                    openAction(letter)
                }
            }
        }
    }

    private func openAction(_ letter: Letter) -> some View {
        Button { open(letter) } label: {
            Text(.mailReaderOpenAction)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .multilineTextAlignment(.center)
                .paeoniaTapTarget()
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(mail.openingLetterID != nil)
        .accessibilityHidden(true)
    }

    private var sealedTitle: some View {
        Text(.mailReaderFrom(people.partnerName))
            .font(PaeoniaTypography.title)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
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
}

private extension MailReaderView {
    func open(_ letter: Letter) {
        guard openRequest == nil, mail.openingLetterID == nil else { return }
        openRequest = Task { await mail.open(letter) }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionSlow)) {
            opening = .flapOpening
        }
    }

    func settle() {
        opening = .closed
        openRequest = nil
        unfolding = nil
    }

    func reveal(_ request: Task<Letter?, Never>) async {
        let opened = await request.value
        guard !Task.isCancelled, request == openRequest else { return }
        guard let opened, opened.unreadable != true else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { settle() }
            return
        }
        PaeoniaHaptics.giftUnwrapped()
        guard !reduceMotion else {
            showLetter()
            return
        }
        // The paper slides up out of the pocket, then grows into the page.
        GameSound.slide.play(in: .app)
        withAnimation(PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionSlow)) {
            opening = .letterOut
        } completion: {
            guard request == openRequest else { return }
            unfold()
        }
    }

    /// The paper grows from the pocket into the page's card, and the page fades in on top of it.
    func unfold() {
        guard cardFrame != .zero else {
            showLetter()
            return
        }
        let paper = CGRect(
            x: envelopeFrame.midX - Self.paperSize.width / 2,
            y: envelopeFrame.midY - Self.paperOutRise - Self.paperSize.height / 2,
            width: Self.paperSize.width,
            height: Self.paperSize.height
        )
        withAnimation(PaeoniaMotion.heroMorph) { unfolding = (paper, cardFrame) }
        withAnimation(PaeoniaMotion.stateChange.delay(PaeoniaMotion.motionMorph - PaeoniaMotion.motionDefault)) {
            openRequest = nil
        } completion: {
            guard openRequest == nil else { return }
            unfolding = nil
            isLetterFocused = true
        }
    }

    func showLetter() {
        withAnimation(PaeoniaMotion.stateChange) {
            openRequest = nil
        } completion: {
            isLetterFocused = true
        }
    }
}

/// The letter itself: its card, who it is from or to, the note and the photo.
struct MailLetterPage: View {
    let letter: Letter
    let people: MailPeople
    var isFocused: AccessibilityFocusState<Bool>.Binding

    @ScaledMetric(relativeTo: .title) private var artWidth: CGFloat = 76
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if DEBUG
    @Environment(\.encryptionAccountPreview) private var encryptionPreview
    #endif

    var body: some View {
        PaeoniaCard(padding: PaeoniaSpacing.space20, surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
                header
                if letter.unreadable == true {
                    unavailable
                } else if let body = letter.body {
                    Text(verbatim: body)
                        .font(.system(.title3, design: .serif))
                        .lineSpacing(PaeoniaSpacing.space4)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("mail.reader.body")
                }
                if let mediaAssetID = letter.mediaAssetID {
                    MailLetterPhoto(
                        mediaAssetID: mediaAssetID,
                        context: .init(.letter, parentID: letter.id, authorID: letter.authorUserID)
                    )
                }
                if isOwn {
                    Text(verbatim: letter.sentStatus(partnerName: people.partnerName))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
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
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(isFocused)
                if let createdAt = letter.createdAt {
                    Text(.mailReaderWritten(createdAt.formatted(date: .long, time: .shortened)))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.mailLetterUnavailableHere)
                .accessibilityIdentifier("mail.reader.unavailable")
            if canAskForHistory {
                Text(.mailLetterAskForHistory)
                    .accessibilityIdentifier("mail.reader.askForHistory")
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Asking doesn't help with a letter this person wrote until the partner opens it.
    private var canAskForHistory: Bool {
        guard letter.state == .opened else { return false }
        #if DEBUG
        if let encryptionPreview { return encryptionPreview.canAskForEarlierHistory }
        #endif
        return EncryptionAccess.shared.state.canAskForEarlierHistory
    }

    private var isOwn: Bool {
        letter.authorUserID == people.currentUserID
    }
}
