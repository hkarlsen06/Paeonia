import UIKit

enum PaeoniaHaptics {
    static func pairedSuccessfully() {
        notify(.success)
    }

    /// Sign-in finished and the next screen has arrived — the moment the user knows
    /// login worked.
    static func signedIn() {
        notify(.success)
    }

    /// The profile setup Continue button: a light send-off tap while the save and the
    /// next screen take over.
    static func profileSetupSent() {
        impact(.light)
    }

    /// Profile setup: the cropped photo landed in the avatar.
    static func profilePhotoSet() {
        impact(.soft, intensity: 0.8)
    }

    /// The join screen's Join button: a light tap while the join runs. The pairing
    /// celebration that follows has its own success haptics.
    static func partnerJoinSent() {
        impact(.light)
    }

    /// A character landed in one of the code cells: a light tick, like a key clicking
    /// into place.
    static func codeCharacterEntered() {
        impact(.light, intensity: 0.6)
    }

    /// Follow the lit cells' wave with a soft tap on alternate cells.
    static func pairingCodeWave(cells: Int, every step: TimeInterval) async {
        for cell in 0 ..< cells {
            guard !Task.isCancelled else { return }
            if cell.isMultiple(of: 2) {
                impact(.soft, intensity: 0.35 + 0.3 * CGFloat(cell) / CGFloat(cells))
            }
            try? await Task.sleep(for: .seconds(step))
        }
    }

    /// Pass no cells when the wave already played. Without a moving wave the
    /// confirmation stands on its own.
    static func pairingCodeAccepted(cells: Int, every step: TimeInterval, reduceMotion: Bool) async {
        if !reduceMotion { await pairingCodeWave(cells: cells, every: step) }
        if !Task.isCancelled { notify(.success) }
    }

    static func pairingLinkBuildUp(intensity: CGFloat) {
        impact(.soft, intensity: intensity)
    }

    static func preparePairingLink() {
        for style: UIImpactFeedbackGenerator.FeedbackStyle in [.soft, .heavy, .light] {
            impactGenerator(for: style).prepare()
        }
        notificationGenerator.prepare()
    }

    static func pairingLinkExplosion() {
        impact(.heavy, intensity: 1)
        notify(.success)
    }

    /// Tapping the button that leaves a celebration, such as a streak milestone.
    static func celebrationContinued() {
        impact(.medium, intensity: 0.85)
    }

    static func pairingCelebrationDismissed() {
        impact(.medium, intensity: 0.85)
        notify(.success)
    }

    /// The heart burst as the day count lands in onboarding's days together reveal
    /// (`RelationshipDaysReveal`).
    static func milestoneReached() {
        notify(.success)
    }

    /// An answer to a question was saved and is on its way: a firm tap and a soft
    /// settle, like sealing an envelope.
    static func answerSent() {
        impact(.rigid, intensity: 0.75)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            impact(.soft, intensity: 0.6)
        }
    }

    static func answerRevealed() {
        notify(.success)
    }

    /// One of the soft taps that build up while the partner's answer is about to show
    /// in the chat.
    static func revealBuildUp(intensity: CGFloat) {
        impact(.soft, intensity: intensity)
    }

    /// The partner's answer lands in the chat after the build-up: a firm hit and a
    /// success.
    static func partnerAnswerLanded() {
        impact(.heavy, intensity: 1)
        notify(.success)
    }

    /// Both partners picked the same person on a "who is more likely" question.
    /// A small tap that sits next to the reveal's own success haptic.
    static func partnerChoiceMatched() {
        impact(.soft, intensity: 0.8)
    }

    static func memorySaved() {
        notify(.success)
    }

    /// The view owns this task, so a touch or a dismissal also stops the trailing taps.
    static func petalShowerFired(reduceMotion: Bool) async {
        notify(.success)
        guard !reduceMotion else { return }
        for (gap, strength) in [(220, 0.55), (280, 0.35), (350, 0.2)] {
            try? await Task.sleep(for: .milliseconds(gap))
            guard !Task.isCancelled else { return }
            impact(.soft, intensity: CGFloat(strength))
        }
    }

    static func paywallArrival(_ cues: [PaeoniaHapticCue]) -> PaeoniaHapticPlayback? {
        PaeoniaHapticPattern.play(cues: cues)
    }

    /// The petals close into the couple's flower, which then opens (`PeonyGathering`).
    static func flowerGathered() -> PaeoniaHapticPlayback? {
        PaeoniaHapticPattern.play(cues: [
            .rise(over: 1.2...2.4, peak: 0.35, sharpness: 0.1),
            .tap(at: 2.45, intensity: 0.6, sharpness: 0.2),
        ])
    }

    /// Onboarding found the Paeonia widget on the Home Screen after the person
    /// went to add it.
    static func widgetAdded() {
        impact(.medium, intensity: 0.9)
        notify(.success)
    }

    /// Onboarding saved the time the question reminder comes.
    static func questionTimeSaved() {
        notify(.success)
    }

    /// The seal on the partner's first drawing breaks: a crisp snap, then a soft
    /// give as the envelope opens.
    static func giftUnwrapped() {
        impact(.rigid, intensity: 0.75)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else {
                return
            }

            impact(.soft, intensity: 0.5)
        }
    }

    /// The last stroke of the partner's first drawing lands.
    static func giftReplayFinished() {
        impact(.medium, intensity: 0.8)
        notify(.success)
    }

    /// One of the inviter's first answers was saved and the next page slides in.
    static func firstDayAnswerSaved() {
        impact(.soft, intensity: 0.8)
    }

    static func storyShared() {
        notify(.success)
    }

    static func validationError() {
        notify(.error)
    }

    static func destructiveActionConfirmed() {
        notify(.warning)
    }

    /// A rough stroke held still turned into a clean shape under the finger.
    static func shapeSnapped() {
        impact(.light)
    }

    static func streakContinued() {
        impact(.light)
    }

    /// One rung of the streak count-up: a soft tap whose strength rises as the
    /// number climbs, so the celebration feels like pressure building.
    static func streakTick(intensity: CGFloat) {
        impact(.soft, intensity: intensity)
    }

    /// The payoff at the top of the streak count-up: a firm hit plus a success
    /// chime the moment the flame fills and the number lands.
    static func streakCelebrated() {
        impact(.heavy, intensity: 1)
        notify(.success)
    }

    /// The flame on the streak sheet tops up to full: a firm hit with a soft tail,
    /// without the success chime that marks earning a streak.
    static func streakFilled() {
        impact(.heavy, intensity: 0.9)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else {
                return
            }

            impact(.soft, intensity: 0.5)
        }
    }

    static func drawingSaved() {
        impact(.rigid, intensity: 0.78)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else {
                return
            }

            impact(.soft, intensity: 0.55)
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else {
                return
            }

            notify(.success)
        }
    }

    static func drawingSent() {
        impact(.light)
    }

    /// A game's main button that moves on without sending anything, such as
    /// "Continue" after a reveal or "Play" on the hub. The same light tap as the
    /// buttons that send a move, so every pink button in a game answers the finger.
    static func gameContinued() {
        impact(.light)
    }

    static func cardOpened() {
        impact(.light, intensity: 0.7)
    }

    /// A wax seal pressed onto an envelope: one firm tap as it lands.
    static func sealPressed() {
        impact(.rigid, intensity: 0.8)
    }

    static func partnerDrawingReceived() {
        impact(.soft)
    }

    /// The partner invites this person into something on a call, such as a live topic round.
    static func partnerInvited() {
        impact(.light)
    }

    /// The partner's hearts start flying across the Home card.
    static func heartsReceived() {
        impact(.soft)
    }

    /// A full word that is not the answer. Two soft taps, because a wrong guess
    /// in a game is not an error.
    static func gameWrongGuess() {
        impact(.soft)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else {
                return
            }

            impact(.soft)
        }
    }

    /// The partner's move made it this person's turn in a game. A knock-knock: a firm
    /// tap, then a lighter one, like someone at the door.
    static func gameYourTurn() {
        impact(.medium, intensity: 0.9)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else {
                return
            }

            impact(.medium, intensity: 0.6)
        }
    }

    /// The partner did something in a game that this person should see, without making
    /// it their turn, such as a wrong guess on their drawing. One crisp notch.
    static func gamePartnerStep() {
        impact(.rigid, intensity: 0.6)
    }

    /// Home's arrow lined up with the partner: one crisp tap, like a dial clicking into place.
    static func compassFoundPartner() {
        impact(.rigid, intensity: 0.8)
    }

    /// The flashlight button in the story camera and in video calls: a firm click when the
    /// light goes on and a softer one when it goes off, like a wall switch.
    static func flashlightSwitched(on isOn: Bool) {
        if isOn {
            impact(.rigid, intensity: 0.9)
        } else {
            impact(.medium, intensity: 0.6)
        }
    }

    static func selection() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    // One generator per type, reused so `prepare()` after each fire keeps the
    // Taptic Engine warm for the next one.
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()
    private static var impactGenerators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]

    private static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        notificationGenerator.notificationOccurred(type)
        notificationGenerator.prepare()
    }

    private static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat? = nil) {
        let generator = impactGenerator(for: style)

        if let intensity {
            generator.impactOccurred(intensity: max(0, min(intensity, 1)))
        } else {
            generator.impactOccurred()
        }
        generator.prepare()
    }

    private static func impactGenerator(
        for style: UIImpactFeedbackGenerator.FeedbackStyle
    ) -> UIImpactFeedbackGenerator {
        if let generator = impactGenerators[style] { return generator }
        let generator = UIImpactFeedbackGenerator(style: style)
        impactGenerators[style] = generator
        return generator
    }
}

extension PaeoniaHaptics {
    static func purchaseStarted() {
        impact(.soft, intensity: 0.75)
    }

    static func confirmed() {
        notify(.success)
    }

    static func crossedActionThreshold() {
        impact(.medium, intensity: 0.65)
    }

    static func photoTaken() {
        impact(.light)
    }

    static func menuOpened() {
        impact(.light, intensity: 0.75)
    }

    static func bannerReceived() {
        impact(.soft, intensity: 0.55)
    }

    static func heartSent() {
        impact(.soft, intensity: 0.7)
    }
}
