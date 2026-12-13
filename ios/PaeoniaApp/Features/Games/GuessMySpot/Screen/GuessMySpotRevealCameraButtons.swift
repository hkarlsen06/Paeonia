import SwiftUI

/// The distance stays clear of both sets of controls. Give it a second row when it needs one.
struct GuessMySpotRevealHeader: View {
    let viewModel: GuessMySpotViewModel
    let timeline: GuessMySpotRevealTimeline
    let finalDistance: Int?
    let isWide: Bool
    let focus: GuessMySpotRevealCameraButtons.Focus?
    @Binding var distanceHeight: CGFloat
    let onSelect: (GuessMySpotRevealCameraButtons.Focus) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if timeline.distanceStep > 0, let finalDistance {
                distance(to: finalDistance)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { distanceHeight = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(!timeline.cardShown)
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
            if timeline.cardShown {
                GuessMySpotRevealCameraButtons(
                    myStyle: viewModel.myStyle,
                    partnerStyle: viewModel.partnerStyle,
                    partnerName: viewModel.partnerName,
                    focus: focus,
                    onSelect: onSelect
                )
                .transition(.opacity)
            }
        }
    }

    private func distance(to final: Int) -> some View {
        let label = GuessMySpotDistanceCapsule(
            counted: timeline.countedDistance, final: final, scale: timeline.capsuleScale
        )
        let leftColumn = isWide ? GuessMySpotRevealView.cardColumn : 0
        let leading = max(leftColumn, timeline.cardShown ? GuessMySpotRevealCameraButtons.width : 0)
        return ViewThatFits(in: .horizontal) {
            label
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, leading)
                .padding(.trailing, timeline.cardShown ? GuessMySpotRevealView.buttonsRoom : 0)
                .padding(.top, PaeoniaSpacing.space8)
            label
                .padding(.top, GuessMySpotRevealView.buttonsRoom)
                .padding(.leading, leftColumn)
                .padding(.horizontal, PaeoniaSpacing.space8)
        }
    }
}

/// The settled reveal's shortcuts in one capsule in the map's top leading corner,
/// as the satellite button sits in its trailing one: to your pin, out to both pins,
/// and to your partner's pin. The one for what the map shows now is off.
struct GuessMySpotRevealCameraButtons: View {
    enum Focus { case mine, both, partner }

    let myStyle: BoardPieceStyle
    let partnerStyle: BoardPieceStyle
    let partnerName: String
    /// What the map shows now. Nil once the map was moved by hand.
    let focus: Focus?
    let onSelect: (Focus) -> Void
    static let width = 3 * PaeoniaSpacing.compactButtonHeight + 2 * (PaeoniaSpacing.space4 + PaeoniaSpacing.space8)

    var body: some View {
        HStack(spacing: 0) {
            button(.mine, label: .guessMySpotRevealCameraMine) { mark(myStyle) }
            button(.both, label: .guessMySpotRevealCameraBoth) {
                Image(systemName: "arrow.down.forward.and.arrow.up.backward")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityHidden(true)
            }
            button(.partner, label: .guessMySpotRevealCameraPartner(partnerName)) { mark(partnerStyle) }
        }
        .padding(.horizontal, PaeoniaSpacing.space4)
        .paeoniaGlassEffect(.regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)), in: Capsule())
        .padding(PaeoniaSpacing.space8)
        .animation(PaeoniaMotion.stateChange, value: focus)
    }

    private func button(
        _ target: Focus,
        label: LocalizedStringResource,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        let isCurrent = focus == target
        return Button {
            PaeoniaHaptics.selection()
            onSelect(target)
        } label: {
            icon()
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .background {
                    if isCurrent {
                        Circle()
                            .strokeBorder(.paeoniaTextPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                            .padding(PaeoniaSpacing.space4)
                            .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(isCurrent)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityLabel(Text(label))
    }

    /// A small copy of the pin's head.
    private func mark(_ style: BoardPieceStyle) -> some View {
        ZStack {
            Circle()
                .fill(style.color)
            Circle()
                .strokeBorder(.paeoniaTextPrimary.paeoniaShade(.dense), lineWidth: 1.5)
            BoardMarkView(style: style, tint: .paeoniaTextInverse)
                .padding(5)
        }
        .frame(width: 26, height: 26)
    }
}
