import PencilKit
import SwiftUI

/// What the guesser looks at inside the square: the live canvas, the replay, or a
/// spinner or a retry while the drawing loads. Pressing anywhere holds the
/// replay at 4x.
struct DrawAndGuessReplayCanvas: View {
    let viewModel: DrawAndGuessViewModel
    let side: CGFloat
    let canPlayReplay: Bool
    let onFinished: () -> Void

    var body: some View {
        ZStack {
            content
            if canPlayReplay {
                overlays
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .modifier(GameReplayGesture(
            isEnabled: canPlayReplay,
            isFastForwarding: viewModel.isFastForwarding,
            setFastForward: { active in
                viewModel.setFastForward(active)
                if active, viewModel.isFastForwarding { PaeoniaHaptics.selection() }
            }
        ))
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.guessSource == .live || viewModel.phase == .watchingLive, let live = viewModel.live {
            WidgetLiveOverlayView(live: live)
                .allowsHitTesting(false)
        } else if viewModel.isReplayReady {
            GameReplaySurface(frames: viewModel.replayFrames, side: side)
                .allowsHitTesting(false)
        } else if viewModel.phase != .reveal {
            // On the reveal, `DrawAndGuessRevealDrawing` shows the spinner or the error.
            DrawAndGuessDrawingPlaceholder(viewModel: viewModel)
        }
    }

    private var overlays: some View {
        ZStack {
            DrawAndGuessReplayProgressLine(viewModel: viewModel, side: side, onFinished: onFinished)
            if viewModel.isFastForwarding {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .padding(PaeoniaSpacing.space12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Use the reaction row's reserved height. Neither the shortcut nor the hold hint covers a clue.
struct DrawAndGuessReplayControls: View {
    let viewModel: DrawAndGuessViewModel
    let canPlayReplay: Bool
    @AppStorage("games.drawAndGuess.holdHintShown") private var holdHintShown = false
    @State private var showsHoldHint = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var canShowHint: Bool { canPlayReplay && !viewModel.canSendLiveReaction }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if viewModel.canSendLiveReaction {
                GameLiveReactionButtons(isAvailable: true, identifierPrefix: "draw", send: viewModel.sendLiveReaction)
                    .transition(.opacity)
            } else if showsHoldHint, canPlayReplay {
                Text(.gamesDrawAndGuessGuessHoldHint)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if canPlayReplay {
                skipButton.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: canPlayReplay)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.canSendLiveReaction)
        .task(id: canShowHint) {
            guard canShowHint, !holdHintShown else {
                showsHoldHint = false
                return
            }
            holdHintShown = true
            showsHoldHint = true
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { showsHoldHint = false }
        }
    }

    private var skipButton: some View {
        Button {
            guard !viewModel.isReplayFinished(atWall: CACurrentMediaTime()) else { return }
            PaeoniaHaptics.selection()
            viewModel.showWholeDrawing()
        } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .accessibilityHidden(true)
                if !viewModel.canSendLiveReaction, !dynamicTypeSize.isAccessibilitySize, !showsHoldHint {
                    Text(.gamesDrawAndGuessGuessReplaySkip)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space12)
            .frame(minHeight: 36)
            .background(.paeoniaSurfaceSecondary, in: Capsule())
            .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityLabel(Text(.gamesDrawAndGuessGuessReplaySkip))
        .accessibilityIdentifier("draw.guess.skipReplay")
    }
}

/// Follows the replay about 30 times a second until it ends, then stops.
private struct DrawAndGuessReplayProgressLine: View {
    let viewModel: DrawAndGuessViewModel
    let side: CGFloat
    let onFinished: () -> Void
    @State private var progress = 0.0

    var body: some View {
        Rectangle()
            .fill(PaeoniaPalette.petalLight.paeoniaShade(.strong))
            .frame(width: side * progress, height: 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .opacity(progress >= 1 ? 0 : 1)
            .task(id: viewModel.phase) {
                while !Task.isCancelled {
                    let wall = CACurrentMediaTime()
                    progress = viewModel.replayProgress(atWall: wall)
                    if progress >= 1 || viewModel.isReplayFinished(atWall: wall) {
                        onFinished()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
    }
}
