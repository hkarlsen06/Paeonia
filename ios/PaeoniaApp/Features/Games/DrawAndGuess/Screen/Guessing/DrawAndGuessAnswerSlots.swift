import SwiftUI

/// The empty slots of the answer, one per letter with a gap between words. Tapping
/// a filled slot sends its tile back, except a slot a hint filled, which is
/// locked and has an accent outline. On the reveal the slots light up. The
/// drawer's result screen shows the partner's slots with it, read only.
struct DrawAndGuessAnswerSlots: View {
    let slots: DrawAndGuessSlots
    let timeline: DrawAndGuessRevealTimeline
    let namespace: Namespace.ID
    /// The round ended, so the slots show the answer.
    let isRevealed: Bool
    /// The right word lights up green. A missed round fills in quietly.
    let litsGreen: Bool
    /// Goes up with each wrong full word, to shake the slots.
    var wrongGuessCount = 0
    /// The wrong word is still in the slots, outlined.
    var isShowingWrongGuess = false
    /// Takes the tile out of the slot at an index. Nil makes the slots read only.
    var removeTile: ((Int) -> Void)?
    var size: DrawAndGuessTileSize = .regular

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The regular slot height with Dynamic Type applied. Other sizes scale from it.
    @ScaledMetric(relativeTo: .title2) private var regularHeight = DrawAndGuessTileSize.regular.height
    @Namespace private var rotorNamespace

    private var slotHeight: CGFloat {
        regularHeight / DrawAndGuessTileSize.regular.height * size.height
    }

    private var wordLengths: [Int] {
        slots.slots.split(whereSeparator: \.isGap).map(\.count)
    }

    var body: some View {
        let layout = DrawAndGuessLetterLayout.answer(
            words: wordLengths, height: slotHeight, accessibility: dynamicTypeSize.isAccessibilitySize
        )
        layout {
            ForEach(slots.slots.filter { !$0.isGap }) { slot in
                slotView(slot)
            }
        }
        .modifier(DrawAndGuessShake(trigger: wrongGuessCount, isEnabled: !reduceMotion))
        .animation(DrawAndGuessTileFlight.animation(reduceMotion: reduceMotion), value: slots)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(answerDescription))
        .accessibilityRotor(Text(.gamesDrawAndGuessGuessEmptyLetters)) {
            ForEach(slots.slots.filter { !$0.isGap && $0.tile == nil }) { slot in
                AccessibilityRotorEntry(
                    Text(.gamesDrawAndGuessSlotEmpty(number(of: slot))),
                    id: slot.id,
                    in: rotorNamespace
                )
            }
        }
        .accessibilityIdentifier("draw.guess.slots")
    }

    private var letterCount: Int {
        slots.slots.count { !$0.isGap }
    }

    // MARK: Slots

    private func slotView(_ slot: DrawAndGuessSlots.Slot) -> some View {
        let number = number(of: slot)
        let isLit = isRevealed && timeline.litLetters >= number
        let letter = slots.shownLetter(at: slot.id, isRevealed: isRevealed, isLit: isLit)
        let fill: Color = isLit && litsGreen ? .paeoniaSuccess : .paeoniaSurfacePrimary
        let textColor: Color = isLit && litsGreen ? .paeoniaTextInverse : .paeoniaTextPrimary
        let removable = canRemove(slot)
        return Button {
            guard removable, let removeTile else { return }
            PaeoniaHaptics.selection()
            GameSound.tap.play()
            removeTile(slot.id)
        } label: {
            ZStack {
                if let tile = slot.tile, let letter {
                    DrawAndGuessTileFace(letter: letter, fill: fill, textColor: textColor, size: size)
                        .modifier(DrawAndGuessTileFlight(id: tile.id, namespace: namespace))
                } else if let letter {
                    DrawAndGuessTileFace(letter: letter, fill: fill, textColor: textColor, size: size)
                } else {
                    emptySlot
                }
            }
            .overlay { outline(of: slot) }
            .modifier(DrawAndGuessLetterPop(isLit: isLit, peak: 1.12, isEnabled: litsGreen && !timeline.wasSkipped))
            .contentShape(Rectangle().inset(by: -2))
        }
        .buttonStyle(.paeoniaPressableIcon)
        .allowsHitTesting(removable)
        .accessibilityRemoveTraits(removable ? [] : .isButton)
        .accessibilityLabel(Text(slotLabel(letter: letter, number: number, isHint: slot.isHint)))
        .accessibilityHint(removable ? Text(.gamesDrawAndGuessSlotRemoveHint) : Text(verbatim: ""))
        .accessibilityRotorEntry(id: slot.id, in: rotorNamespace)
    }

    /// The orange outline of a wrong word, and the outline of a letter a hint placed.
    private func outline(of slot: DrawAndGuessSlots.Slot) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                .strokeBorder(.paeoniaWarning, lineWidth: 2)
                .opacity(isShowingWrongGuess && slot.tile != nil && !slot.isHint ? 1 : 0)
                .animation(PaeoniaMotion.buttonPress, value: isShowingWrongGuess)
            RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                .strokeBorder(.paeoniaOrnament, lineWidth: PaeoniaRadius.strokeEmphasis)
                .opacity(slot.isHint && !isRevealed ? 1 : 0)
        }
    }

    private func canRemove(_ slot: DrawAndGuessSlots.Slot) -> Bool {
        slot.tile != nil && !slot.isHint && !isRevealed && removeTile != nil
    }

    private var emptySlot: some View {
        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
            .fill(.paeoniaSurfaceSecondary)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(.paeoniaTextTertiary)
                    .frame(height: 2)
                    .padding(.horizontal, PaeoniaSpacing.space8)
                    .padding(.bottom, PaeoniaSpacing.space8)
            }
    }

    // MARK: Labels

    /// The position of the slot among the letters, starting at 1.
    private func number(of slot: DrawAndGuessSlots.Slot) -> Int {
        slots.slots.prefix(slot.id + 1).count { !$0.isGap }
    }

    private func slotLabel(letter: Character?, number: Int, isHint: Bool) -> LocalizedStringResource {
        guard let letter else { return .gamesDrawAndGuessSlotEmpty(number) }
        if isHint && !isRevealed {
            return .gamesDrawAndGuessSlotHint(number, String(letter))
        }
        return .gamesDrawAndGuessSlotFilled(number, String(letter))
    }

    /// "Answer, 2 words, 3 and 5 letters".
    private var answerDescription: LocalizedStringResource {
        let counts = wordLengths
        if counts.count <= 1 {
            return .gamesDrawAndGuessGuessAnswerOneWord(letterCount)
        }
        let list = counts.map(String.init).formatted(.list(type: .and))
        return .gamesDrawAndGuessGuessAnswerWords(counts.count, list)
    }
}
