import SwiftUI

/// Who joined, and whether they get the letter. Nothing has been sealed or sent when this shows,
/// and only the button that names them gives it. Without a name there is no such button. The letter
/// can still be read, changed and deleted.
struct WaitingLetterGivingView: View {
    struct Partner: Equatable {
        /// The partner's own name, never a nickname. Nil until their phone has shared it
        /// (`PairingShares`), which takes their open app.
        let name: String?
        let photoAssetID: UUID?

        var shownName: String { name ?? String(localized: .pairingCelebrationPartnerName) }
    }

    let letter: WaitingLetterModel
    let partner: Partner
    /// After the person left someone who wasn't the right one.
    let onLeft: () async -> Void
    /// Puts Us in place under this screen, which then fades.
    let onGoingToUs: () async -> Void
    let onClose: () -> Void

    /// Opened by Continue on the celebration, so this screen leads on to Us. The celebration goes
    /// while it is still up.
    @State private var followsCelebration: Bool
    /// The first time the person sees who joined, so the title says that they are here.
    @State private var isMeeting: Bool
    /// The partner's name once the person has had time to see it. Give takes no tap before that. The
    /// name can come while the screen is open and put the button under a finger on its way to Later.
    @State private var seenName: String?
    @State private var pose = WaitingLetterEnvelope.Pose.open
    /// How many slips the envelope closed over. Set once the letter is given.
    @State private var given: Int?
    /// The way from the envelope's place to the portrait, once it flies.
    @State private var flight: CGSize?
    @State private var hasArrived = false
    @State private var showsGiven = false
    @State private var isGoingToUs = false
    @State private var hasFaded = false
    @State private var isReading = false
    @State private var isFinishing = false
    @State private var isConfirmingLeave = false
    @State private var portraitFrame = CGRect.zero
    @State private var envelopeFrame = CGRect.zero
    @ScaledMetric(relativeTo: .largeTitle) private var portrait: CGFloat = 88
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 200
    /// Its own, for what goes wrong here. The app's banners wait under this screen, since news about
    /// the partner could cover the line that says a sentence will be deleted.
    @State private var bannerCenter = PaeoniaBannerCenter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private static let portraitID = "waitingLetter.portrait"

    init(
        letter: WaitingLetterModel, partner: Partner, followsCelebration: Bool,
        onLeft: @escaping () async -> Void, onGoingToUs: @escaping () async -> Void, onClose: @escaping () -> Void
    ) {
        self.letter = letter
        self.partner = partner
        self.onLeft = onLeft
        self.onGoingToUs = onGoingToUs
        self.onClose = onClose
        _followsCelebration = State(initialValue: followsCelebration)
        _isMeeting = State(initialValue: followsCelebration || letter.greetsPartner)
        _seenName = State(initialValue: partner.name)
    }

    private var slips: Int { given ?? letter.sentenceCount }
    /// Without a sentence in the envelope there is nothing to give yet.
    private var hasSentences: Bool { slips > 0 }
    private var canSeeWhoJoined: Bool { partner.name != nil }
    /// The buttons scroll with the page (`OnboardingPage`), so the last of them can be out of sight.
    private var scrollsActions: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }
    /// The person deleted the letter from here.
    private var isEmptied: Bool { given == nil && !isFinishing && letter.letter?.hasContent != true }

    var body: some View {
        ScrollViewReader { scroll in
            OnboardingPage(placement: .standalone) {
                who
                    .id(Self.portraitID)
                    // The letter goes in behind it.
                    .zIndex(1)

                header
                    .opacity(given == nil ? 1 : 0)
                    .accessibilityHidden(true, isEnabled: given != nil)
                    .overlay(alignment: .top) { onItsWay }

                envelope
            } actions: {
                actions { give(scroll) }
                    .opacity(given == nil ? 1 : 0)
                    .disabled(given != nil || isGoingToUs)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: given)
        .animation(PaeoniaMotion.stateChange, value: canSeeWhoJoined)
        .opacity(hasFaded ? 0 : 1)
        // Us is in place behind this screen when it fades.
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .sheet(isPresented: $isReading) {
            WaitingLetterReadingView(letter: letter)
        }
        .fullScreenCover(isPresented: $isFinishing) {
            WaitingLetterWritingView(letter: letter, returnsToInvite: false) { isFinishing = false }
                .environment(bannerCenter)
                .paeoniaBanner(bannerCenter)
        }
        .onChange(of: isEmptied) { _, isEmptied in
            if isEmptied { goToUs(after: PaeoniaMotion.stateChangeSettled) }
        }
        .paeoniaBanner(bannerCenter)
        .task(id: partner.name) {
            if seenName != partner.name { seenName = nil }
            guard let name = partner.name, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            seenName = name
            // The card on Us changes with it, and this screen covers that by now.
            letter.meetPartner()
        }
    }

    private var who: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: partner.photoAssetID, name: partner.shownName, tint: .paeoniaPartner,
            size: min(portrait, 120), isCurrentUser: false
        )
        .background { WaitingLetterRing(plays: hasArrived && !reduceMotion) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { portraitFrame = $0 }
        // The title under it says the name, before the buttons.
        .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("waitingLetter.give.title")

            Text(message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private var title: LocalizedStringResource {
        guard let name = partner.name else { return .waitingLetterReadTitle }
        return isMeeting ? .waitingLetterGiveJoinedTitle(name) : .waitingLetterGiveTitle(name)
    }

    private var message: LocalizedStringResource {
        switch slips {
        case 0: .waitingLetterGiveMessageUnfinished
        case _ where !canSeeWhoJoined: .waitingLetterGiveMessageNoName
        case _ where isMeeting: .waitingLetterGiveJoinedMessage
        case 1: .waitingLetterGiveMessageOne
        default: .waitingLetterGiveMessageMany(slips)
        }
    }

    private var onItsWay: some View {
        Text(.waitingLetterGiveGiven(partner.shownName))
            .font(PaeoniaTypography.collectionHeroTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(showsGiven ? 1 : 0)
            .accessibilityHidden(!showsGiven)
            .accessibilityIdentifier("waitingLetter.give.given")
    }

    private var envelope: some View {
        let width = min(envelopeWidth, 260)
        return VStack(spacing: PaeoniaSpacing.space8) {
            Button(action: openLetter) {
                ZStack {
                    WaitingLetterEnvelope(width: width, slips: slips, pose: pose)
                        // With Reduce Motion the sealed envelope fades in, and no flap turns.
                        .id(reduceMotion && pose == .sealed)
                        .transition(.opacity)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { envelopeFrame = $0 }
                .scaleEffect(flight == nil ? 1 : 0.28)
                .offset(flight ?? .zero)
                .opacity(hasArrived ? 0 : 1)
                .padding(.top, WaitingLetterEnvelope.rise(in: width))
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableCard)
            .allowsHitTesting(given == nil)
            .accessibilityLabel(Text(.waitingLetterWriteRead))
            .accessibilityIdentifier("waitingLetter.give.read")
            // Without a sentence in it, the big button leads to the paper.
            .accessibilityHidden(true, isEnabled: given != nil || !hasSentences)

            if hasSentences {
                underEnvelope
                    .opacity(given == nil ? 1 : 0)
                    .allowsHitTesting(given == nil)
                    .accessibilityHidden(true, isEnabled: given != nil)
            }
        }
    }

    private func openLetter() {
        if hasSentences { isReading = true } else { isFinishing = true }
    }

    /// Small print that belongs to the envelope, since a button here would look like a step on the way
    /// to Give. A sentence that never went into the envelope may well be finished, so the line about
    /// it comes first.
    private var underEnvelope: some View {
        VStack(spacing: 0) {
            if letter.unfinished.isStarted {
                Text(.waitingLetterGiveUnfinished)
                    .accessibilityIdentifier("waitingLetter.give.unfinished")
            }

            Button(action: openLetter) {
                Text(letter.unfinished.isStarted ? .waitingLetterGiveAddHint : .waitingLetterGiveReadHint)
                    .padding(.bottom, PaeoniaSpacing.space12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // VoiceOver has the envelope to open, and only hears how to save that sentence.
            .accessibilityHidden(true, isEnabled: !letter.unfinished.isStarted)
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The buttons

private extension WaitingLetterGivingView {
    /// The way out is a footnote in last place, always in sight. Where the buttons scroll it comes
    /// right before Give instead, and VoiceOver reads it there at every text size, so nobody gives
    /// the letter before they know that they can say no.
    func actions(_ give: @escaping () -> Void) -> some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            if scrollsActions { wrongButton }

            if canSeeWhoJoined || !hasSentences {
                Button(action: hasSentences ? give : { isFinishing = true }) {
                    Text(hasSentences ? .waitingLetterGiveButton(partner.shownName) : .waitingLetterGiveFinish)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .padding(.bottom, PaeoniaSpacing.space8)
                .accessibilitySortPriority(2)
                .accessibilityIdentifier(hasSentences ? "waitingLetter.give" : "waitingLetter.give.finish")
            }

            Button { goToUs() } label: {
                Text(.waitingLetterGiveLater)
            }
            .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isGoingToUs && given == nil))
            .accessibilitySortPriority(1)
            .accessibilityIdentifier("waitingLetter.give.later")

            if !scrollsActions {
                wrongButton
                    .padding(.top, PaeoniaSpacing.space8)
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(letter.isLeaving)
        .accessibilityElement(children: .contain)
    }

    /// Offered while the partner is new. After that the ordinary way out is in settings.
    @ViewBuilder
    var wrongButton: some View {
        if letter.isPartnerNew {
            Button {
                isConfirmingLeave = true
            } label: {
                Text(.waitingLetterGiveWrong)
                    .font(.footnote)
            }
            .buttonStyle(PaeoniaQuietButtonStyle(isLoading: letter.isLeaving))
            .accessibilitySortPriority(3)
            .accessibilityIdentifier("waitingLetter.give.wrong")
            .alert(Text(.pairingUnpairConfirmTitle(partner.shownName)), isPresented: $isConfirmingLeave) {
                Button(role: .destructive, action: leave) {
                    Text(.pairingUnpairConfirmAction)
                }
                Button(role: .cancel) {} label: {
                    Text(.pairingUnpairConfirmCancel)
                }
            } message: {
                Text(.waitingLetterGiveWrongMessage(partner.shownName))
            }
        }
    }

    /// Saves the choice, then closes the envelope and lets it go. The letter is on its way by
    /// then, whatever the animation does.
    func give(_ scroll: ScrollViewProxy) {
        let slips = letter.sentenceCount
        guard given == nil, let name = partner.name, name == seenName else { return }
        guard letter.give() else {
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)), for: .waitingLetter)
            return
        }
        given = slips
        if scrollsActions {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment) {
                scroll.scrollTo(Self.portraitID, anchor: .top)
            }
        }
        Task {
            await sealAndSend()
            await sayItIsOnItsWay()
            goToUs()
        }
    }

    private func sealAndSend() async {
        guard !reduceMotion else {
            withAnimation(PaeoniaMotion.stateChange) { pose = .sealed }
            PaeoniaHaptics.sealPressed()
            try? await Task.sleep(for: .seconds(0.4))
            return
        }
        withAnimation(.easeInOut(duration: 0.24)) { pose = .filled }
        try? await Task.sleep(for: .seconds(0.24))
        GameSound.fold.play(in: .app)
        withAnimation(PaeoniaMotion.envelopeClose) { pose = .closing }
        try? await Task.sleep(for: .seconds(0.55))
        withAnimation(.spring(duration: 0.4, bounce: 0.35)) { pose = .sealed }
        PaeoniaHaptics.sealPressed()
        try? await Task.sleep(for: .seconds(0.55))
        GameSound.send.play(in: .app)
        withAnimation(.timingCurve(0.5, 0, 0.25, 1, duration: 0.6)) {
            flight = CGSize(
                width: portraitFrame.midX - envelopeFrame.midX, height: portraitFrame.midY - envelopeFrame.midY
            )
        }
        try? await Task.sleep(for: .seconds(0.52))
        PaeoniaHaptics.answerSent()
        hasArrived = true
    }

    /// Long enough to read, and for VoiceOver to say.
    private func sayItIsOnItsWay() async {
        withAnimation(PaeoniaMotion.meaningfulMoment) { showsGiven = true }
        var announcement = AttributedString(String(localized: .waitingLetterGiveGiven(partner.shownName)))
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
        try? await Task.sleep(for: .seconds(usesVoiceOver ? 2.6 : 1.3))
    }

    /// After the celebration this screen fades from Us. Opened from the card there, it only fades
    /// once the letter is given, and closes the way it came otherwise.
    func goToUs(after pause: Duration = .zero) {
        guard !isGoingToUs else { return }
        guard followsCelebration || given != nil else { return onClose() }
        isGoingToUs = true
        Task {
            if pause > .zero { try? await Task.sleep(for: pause) }
            await onGoingToUs()
            withAnimation(PaeoniaMotion.easeOut(duration: Self.fade)) { hasFaded = true }
            try? await Task.sleep(for: .seconds(Self.fade))
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { onClose() }
        }
    }

    private static var fade: TimeInterval { 0.4 }

    func leave() {
        PaeoniaHaptics.destructiveActionConfirmed()
        Task {
            guard await letter.leaveWrongPerson() else {
                bannerCenter.show(.error(message: String(localized: .pairingUnpairFailed)), for: .waitingLetter)
                return
            }
            await onLeft()
            onClose()
        }
    }
}

/// One soft ring from the partner's picture as the letter goes in behind it.
private struct WaitingLetterRing: View {
    let plays: Bool

    private struct Wave {
        var scale = 1.0
        var opacity = 0.0
    }

    var body: some View {
        Circle()
            .stroke(.paeoniaPartner, lineWidth: 2)
            .keyframeAnimator(initialValue: Wave(), trigger: plays) { ring, wave in
                ring.scaleEffect(wave.scale).opacity(wave.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    MoveKeyframe(1)
                    CubicKeyframe(1.8, duration: 0.9, startVelocity: 1.8, endVelocity: 0)
                }
                KeyframeTrack(\.opacity) {
                    MoveKeyframe(0.7)
                    LinearKeyframe(0, duration: 0.9, timingCurve: .easeOut)
                }
            }
            .allowsHitTesting(false)
    }
}
