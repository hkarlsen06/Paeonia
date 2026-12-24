import SwiftUI

/// Who joined, and whether they get the letter. Nothing has been sealed or sent when this shows,
/// and only the button that names them gives it.
struct WaitingLetterGivingView: View {
    struct Partner: Equatable {
        let name: String
        let photoAssetID: UUID?
    }

    let letter: WaitingLetterModel
    let partner: Partner
    /// After the person left someone who wasn't the right one.
    let onLeft: () async -> Void
    let onClose: () -> Void

    @State private var pose = WaitingLetterEnvelope.Pose.open
    /// How many slips the envelope closed over. Set once the letter is given.
    @State private var given: Int?
    @State private var hasFlown = false
    @State private var isReading = false
    @State private var isFinishing = false
    @State private var isConfirmingLeave = false
    @ScaledMetric(relativeTo: .largeTitle) private var portrait: CGFloat = 88
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 200
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var slips: Int { given ?? letter.sentenceCount }
    /// Without a finished sentence there is nothing to give yet.
    private var hasSentences: Bool { slips > 0 }

    var body: some View {
        OnboardingPage(placement: .standalone) {
            PaeoniaCoupleAvatar(
                mediaAssetID: partner.photoAssetID, name: partner.name, tint: .paeoniaPartner,
                size: min(portrait, 120), isCurrentUser: false
            )
            .accessibilityHidden(true)
            .opacity(given == nil ? 1 : 0)

            header
                .opacity(given == nil ? 1 : 0)

            envelope
        } actions: {
            actions
                .opacity(given == nil ? 1 : 0)
                .disabled(given != nil)
        }
        .animation(PaeoniaMotion.stateChange, value: given)
        .interactiveDismissDisabled()
        .sheet(isPresented: $isReading) {
            WaitingLetterReadingView(letter: letter)
        }
        .fullScreenCover(isPresented: $isFinishing) {
            WaitingLetterWritingView(letter: letter, returnsToInvite: false) { isFinishing = false }
                .environment(bannerCenter)
                .paeoniaBanner(bannerCenter)
        }
        .onChange(of: letter.letter?.hasContent == true) { _, hasContent in
            // The person deleted the letter from here.
            if !hasContent, given == nil { onClose() }
        }
    }

    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(.waitingLetterGiveTitle(partner.name))
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)

            Text(message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private var message: LocalizedStringResource {
        switch slips {
        case 0: .waitingLetterGiveMessageUnfinished
        case 1: .waitingLetterGiveMessageOne
        default: .waitingLetterGiveMessageMany(slips)
        }
    }

    private var envelope: some View {
        let width = min(envelopeWidth, 260)
        return VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                isReading = true
            } label: {
                ZStack {
                    WaitingLetterEnvelope(width: width, slips: slips, pose: pose)
                        // With Reduce Motion the sealed envelope fades in, and no flap turns.
                        .id(reduceMotion && pose == .sealed)
                        .transition(.opacity)
                }
                .padding(.top, WaitingLetterEnvelope.rise(in: width))
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableCard)
            .allowsHitTesting(given == nil && hasSentences)
            // The button under it says the same in words.
            .accessibilityHidden(true)
            .offset(y: hasFlown ? -900 : 0)
            .scaleEffect(hasFlown ? 0.7 : 1)

            if hasSentences {
                underEnvelope
                    .opacity(given == nil ? 1 : 0)
            }
        }
    }

    private var underEnvelope: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            Button {
                isReading = true
            } label: {
                Text(.waitingLetterGiveRead)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("waitingLetter.give.read")

            if letter.unfinished.isStarted {
                Text(.waitingLetterGiveUnfinished)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            Button(action: hasSentences ? give : { isFinishing = true }) {
                Text(hasSentences ? .waitingLetterGiveButton(partner.name) : .waitingLetterGiveFinish)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .padding(.bottom, PaeoniaSpacing.space8)
            .accessibilityIdentifier(hasSentences ? "waitingLetter.give" : "waitingLetter.give.finish")

            Button(action: onClose) {
                Text(.waitingLetterGiveLater)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("waitingLetter.give.later")

            Button {
                isConfirmingLeave = true
            } label: {
                Text(.waitingLetterGiveWrong)
            }
            .buttonStyle(PaeoniaQuietButtonStyle(isLoading: letter.isLeaving))
            .accessibilityIdentifier("waitingLetter.give.wrong")
            .alert(Text(.pairingUnpairConfirmTitle(partner.name)), isPresented: $isConfirmingLeave) {
                Button(role: .destructive, action: leave) {
                    Text(.pairingUnpairConfirmAction)
                }
                Button(role: .cancel) {} label: {
                    Text(.pairingUnpairConfirmCancel)
                }
            } message: {
                Text(.waitingLetterGiveWrongMessage(partner.name))
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(letter.isLeaving)
    }
}

private extension WaitingLetterGivingView {
    /// Saves the choice, then closes the envelope and lets it go. The letter is on its way by
    /// then, whatever the animation does.
    func give() {
        let slips = letter.sentenceCount
        guard given == nil, letter.give() else {
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)), for: .waitingLetter)
            return
        }
        given = slips
        AccessibilityNotification.Announcement(String(localized: .waitingLetterGiveGiven(partner.name))).post()
        Task {
            await sealAndSend()
            onClose()
        }
    }

    private func sealAndSend() async {
        guard !reduceMotion else {
            withAnimation(PaeoniaMotion.stateChange) { pose = .sealed }
            PaeoniaHaptics.sealPressed()
            try? await Task.sleep(for: .seconds(0.9))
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
        PaeoniaHaptics.answerSent()
        withAnimation(.easeIn(duration: 0.42)) { hasFlown = true }
        try? await Task.sleep(for: .seconds(0.42))
    }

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
