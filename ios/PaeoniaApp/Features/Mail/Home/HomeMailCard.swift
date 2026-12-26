import SwiftUI

/// The Mail card on the Us tab. A letter that waits for this person shows as a sealed
/// envelope that opens it, among the cards on the first screen. Otherwise one short row offers
/// to write a letter, or to finish the one being written where the person left it. That row
/// sits under the tiles, so it takes no height from the map.
/// The mailbox is a tap away in every case: the write row links to it, and a waiting letter opens
/// on top of it. A problem that came up after the Mail sheet closed shows here.
struct HomeMailCard: View {
    let mail: MailViewModel
    let partnerName: String
    /// The letter this person wrote while they waited for their partner, once its own card is gone.
    var letterToGive: WaitingLetterModel?
    /// Whether the partners have parted after the goodbye a hidden letter waits for.
    var isOver: (LetterGoodbye) -> Bool = { _ in false }

    @ScaledMetric(relativeTo: .body) private var artWidth: CGFloat = 76
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        let waiting = mail.waiting
        Group {
            if waiting.isEmpty {
                writeRow(isDraft: showsDraft)
            } else {
                waitingCard(waiting)
            }
        }
        .mailNotices(mail, bannerCenter: bannerCenter, when: mail.presentation == nil && !mail.isHidingLetter)
    }

    /// The partner may sit beside the author until the goodbye, so until then nothing here says that
    /// a hidden letter waits to be finished. The row still opens it.
    private var showsDraft: Bool {
        guard let draft = mail.composer.draft else { return false }
        return draft.goodbye.map(isOver) ?? true
    }

    /// As tall as the locked answer row, like the visit question.
    private func writeRow(isDraft: Bool) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return PaeoniaCard(padding: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                letterToGiveRow
                forLaterRow
                layout {
                    Button {
                        mail.openDraft()
                    } label: {
                        HStack(spacing: PaeoniaSpacing.space12) {
                            HomeCardIcon(systemName: isDraft ? "pencil.line" : "envelope.fill")
                            Text(isDraft ? .mailCardDraft(partnerName) : .mailCardWriteTo(partnerName))
                                .font(PaeoniaTypography.bodyEmphasis)
                                .foregroundStyle(.paeoniaTextPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .paeoniaTapTarget()
                    }
                    .buttonStyle(.paeoniaPressableRow)
                    .accessibilityIdentifier(isDraft ? "home.mail.draft" : "home.mail.write")
                    mailboxButton
                }
            }
            .narrowsToHomeTiles(.trailing)
        }
    }

    /// How many letters the person can open when a moment comes. It never says which moments,
    /// since others can see this screen, and it stays as quiet as the row under it.
    @ViewBuilder
    private var forLaterRow: some View {
        let count = mail.forLater.count
        if count > 0 {
            quietRow(count == 1 ? .mailCardLaterOne(partnerName) : .mailCardLaterMany(count, partnerName)) {
                mail.present()
            } icon: {
                MailSealedEnvelope(width: 32, isForLater: true)
            }
            .accessibilityIdentifier("home.mail.forLater")
            Divider()
        }
    }

    /// It opens the same screen as the card did, where the letter can be read, given or deleted.
    @ViewBuilder
    private var letterToGiveRow: some View {
        if let letterToGive {
            quietRow(.waitingLetterHomeTitle(partnerName)) {
                letterToGive.isGiving = true
            } icon: {
                WaitingLetterEnvelope(width: 32, slips: letterToGive.sentenceCount)
                    .padding(.top, WaitingLetterEnvelope.rise(in: 32))
            }
            .accessibilityIdentifier("home.mail.waitingLetter")
            Divider()
        }
    }

    private func quietRow(
        _ title: LocalizedStringResource, action: @escaping () -> Void, @ViewBuilder icon: () -> some View
    ) -> some View {
        let icon = icon()
        return Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space12) {
                icon
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
            .paeoniaTapTarget()
        }
        .buttonStyle(.paeoniaPressableRow)
    }

    private func waitingCard(_ waiting: [Letter]) -> some View {
        PaeoniaCard(surface: .attention) {
            Button {
                if let letter = waiting.first {
                    PaeoniaHaptics.cardOpened()
                    mail.present(MailPresentation(path: [.reader(letter.id)]))
                }
            } label: {
                row(waiting: waiting)
            }
            .buttonStyle(.paeoniaSquish)
            .accessibilityIdentifier("home.mail.open")
        }
    }

    private var mailboxButton: some View {
        Button {
            mail.present()
        } label: {
            Text(.mailMailboxTitle)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .paeoniaTapTarget()
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("home.mail.mailbox")
    }

    private func row(waiting: [Letter]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        let width = min(artWidth, 120)
        return layout {
            HomeWaitingEnvelope(width: width, count: waiting.count)
            Text(title(waiting: waiting.count))
                .paeoniaRollingNumber(Double(waiting.count))
                .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: waiting.count)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // On the map layout the envelope lines up with the calendar under it and the
        // question's envelope above it, and the chevron with the drawing's right edge.
        .narrowsToHomeTiles()
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
        .contentShape(Rectangle())
    }

    private func title(waiting count: Int) -> LocalizedStringResource {
        count == 1 ? .mailCardWaitingOne(partnerName) : .mailCardWaitingMany(count, partnerName)
    }
}

/// The envelope on the waiting card. Soon after it appears, and again when another letter
/// arrives, it hops once as if the letter inside nudged it. It squashes under the finger.
private struct HomeWaitingEnvelope: View {
    let width: CGFloat
    /// How many letters wait.
    let count: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.launchIntroComplete) private var launchIntroComplete
    @State private var nudges = 0

    private struct Nudge {
        /// How far it rises, as a share of its width.
        var lift = 0.0
        var tilt = 0.0
        var scaleX = 1.0
        var scaleY = 1.0
    }

    var body: some View {
        MailSealedEnvelope(width: width)
            .keyframeAnimator(initialValue: Nudge(), trigger: reduceMotion ? 0 : nudges) {
                [reduceMotion, width] envelope, nudge in
                let nudge = reduceMotion ? Nudge() : nudge
                envelope
                    .scaleEffect(x: nudge.scaleX, y: nudge.scaleY, anchor: .bottom)
                    .rotationEffect(.degrees(nudge.tilt), anchor: .bottom)
                    // The lift stays as on a default-size envelope, so a large one stays inside the card.
                    .offset(y: -nudge.lift * min(width, 76))
            } keyframes: { _ in
                Self.nudgeKeyframes
            }
            .squishesWhenPressed()
            .task(id: launchIntroComplete && !reduceMotion) {
                // Waits for the launch and for Home's cards to glide into place, since the card
                // usually arrives in that glide and a hop inside it is lost.
                guard launchIntroComplete, !reduceMotion, nudges == 0 else { return }
                try? await Task.sleep(for: .seconds(PaeoniaMotion.homeLayoutDuration + 0.3))
                guard !Task.isCancelled, nudges == 0 else { return }
                nudges += 1
            }
            .onChange(of: count) { old, new in
                if new > old, !reduceMotion { nudges += 1 }
            }
    }

    /// Crouches, hops with a tilt, lands a little flat, and settles.
    @KeyframesBuilder<Nudge> nonisolated private static var nudgeKeyframes: some Keyframes<Nudge> {
        KeyframeTrack(\.lift) {
            LinearKeyframe(0, duration: 0.08)
            CubicKeyframe(0.12, duration: 0.14)
            CubicKeyframe(0, duration: 0.13)
        }
        KeyframeTrack(\.tilt) {
            LinearKeyframe(0, duration: 0.08)
            CubicKeyframe(-4, duration: 0.14)
            CubicKeyframe(2.5, duration: 0.2)
            SpringKeyframe(0, duration: 0.4, spring: .bouncy)
        }
        KeyframeTrack(\.scaleX) {
            CubicKeyframe(1.06, duration: 0.08)
            CubicKeyframe(0.97, duration: 0.14)
            CubicKeyframe(1, duration: 0.13)
            CubicKeyframe(1.06, duration: 0.07)
            SpringKeyframe(1, duration: 0.35, spring: .bouncy)
        }
        KeyframeTrack(\.scaleY) {
            CubicKeyframe(0.92, duration: 0.08)
            CubicKeyframe(1.05, duration: 0.14)
            CubicKeyframe(1, duration: 0.13)
            CubicKeyframe(0.92, duration: 0.07)
            SpringKeyframe(1, duration: 0.35, spring: .bouncy)
        }
    }
}
