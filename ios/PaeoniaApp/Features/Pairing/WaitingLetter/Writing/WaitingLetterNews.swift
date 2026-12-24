import SwiftUI

/// The close button, and beside it the news that the partner is here. It fits in that row, so it
/// covers nothing and the paper stays where it is.
struct WaitingLetterPaperTop: View {
    let joiner: String?
    /// How far in from the leading edge an iPad window's own controls reach. The close button starts
    /// after them where the row is under them.
    let windowControls: CGFloat
    /// Saves what is written and closes the paper.
    let onClose: () -> Void

    /// Where the row starts. A wide window centers the page, clear of the controls.
    @State private var leading = CGFloat.infinity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        layout {
            closeButton
                .padding(.leading, max(0, windowControls - leading))
            if let joiner {
                WaitingLetterNews(name: joiner, onOpen: onClose)
                    .frame(maxWidth: .infinity, alignment: isLarge ? .leading : .trailing)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minX } action: { leading = $0 }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .background(.paeoniaSurfaceSecondary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityLabel(Text(.commonClose))
        .accessibilityIdentifier("waitingLetter.close")
    }
}

/// The partner joined while this person was writing to them. It stays until the paper is put away.
/// The tap does what the close button does, and the celebration comes next.
struct WaitingLetterNews: View {
    let name: String
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var burst: CGFloat = 56

    /// A capsule on one line, and still round at the corners when a long name takes two.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: PaeoniaSpacing.compactButtonHeight / 2, style: .continuous)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: "heart.fill")
                    .accessibilityHidden(true)
                // The give screen says the same words once the celebration is over.
                Text(.waitingLetterGiveJoinedTitle(name))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.button)
            .foregroundStyle(.paeoniaTextInverse)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaAccentPrimary, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .background {
            if !reduceMotion {
                MilestoneHeartBurst(unit: min(burst, 72))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityHint(Text(.waitingLetterWriteJoinedHint))
        .accessibilityIdentifier("waitingLetter.joined")
        .onAppear {
            PaeoniaHaptics.heartsReceived()
            var announcement = AttributedString(String(localized: .waitingLetterGiveJoinedTitle(name)))
            announcement.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}
