import SwiftUI

// MARK: - Gestures

extension ThreadChatMessageRow {
    // MARK: - Times

    private static let rowSpace = "ThreadChatMessageRow"

    func timestampRevealContainer(@ViewBuilder content: () -> some View) -> some View {
        content()
            .coordinateSpace(.named(Self.rowSpace))
            .offset(x: isCurrentUser ? -timestampReveal.offset : 0)
            .overlay(alignment: .trailing) { timestampColumn }
            .overlay(alignment: isCurrentUser ? .leading : .trailing) {
                ThreadChatHorizontalPanSurface(
                    targetKind: .timestampRevealGutter,
                    minimumDistance: ThreadChatTimestampRevealResolver.minimumDistance,
                    direction: .left,
                    onChanged: handleTimestampRevealChanged,
                    onEnded: handleTimestampRevealEnded
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(width: timestampSurfaceWidth)
            }
            .onPreferenceChange(ThreadChatPayloadLeadingKey.self) { payloadLeading = $0 }
    }

    @ViewBuilder
    private var timestampColumn: some View {
        if row.message != nil || row.isAnswer {
            Text(row.createdAt, format: .dateTime.hour().minute())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.paeoniaTextTertiary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, PaeoniaSpacing.space8)
                .padding(.vertical, PaeoniaSpacing.space4)
                .background(.paeoniaBackgroundPrimary, in: Capsule())
                .padding(.trailing, PaeoniaSpacing.space4)
                .opacity(min(max(timestampReveal.offset / ThreadChatTimestampRevealResolver.revealWidth, 0), 1))
                .allowsHitTesting(false)
                // The time only shows while swiping. VoiceOver reads the row instead.
                .accessibilityHidden(true)
        }
    }

    /// Your messages take the swipe in the empty space left of the bubble, so the
    /// bubble's own reply swipe keeps working. Other rows take it everywhere, because
    /// their reply swipe goes the other way or they have none.
    private var timestampSurfaceWidth: CGFloat? {
        guard isCurrentUser, onReply != nil, row.message != nil || row.isAnswer else { return nil }
        return max(0, payloadLeading ?? PaeoniaSpacing.space40)
    }

    private func handleTimestampRevealChanged(_ value: ThreadChatDragValue) {
        guard let offset = ThreadChatTimestampRevealResolver.clampedRevealOffset(
            horizontal: value.translation.width,
            vertical: value.translation.height
        ) else { return }
        timestampReveal.offset = offset
    }

    private func handleTimestampRevealEnded(_ value: ThreadChatDragValue) {
        if !value.isCancelled { handleTimestampRevealChanged(value) }
        guard timestampReveal.offset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            timestampReveal.offset = 0
        }
    }

    // MARK: - Reply swipe

    private var replyDirection: ThreadChatSwipeDirection {
        isCurrentUser ? .left : .right
    }

    @ViewBuilder
    func replySwipeContainer(@ViewBuilder content: () -> some View) -> some View {
        if onReply != nil {
            content()
                .background { payloadReader }
                .contentShape(Rectangle())
                .overlay {
                    ThreadChatHorizontalPanSurface(
                        targetKind: .replyPayload(direction: replyDirection),
                        minimumDistance: ThreadChatReplySwipeResolver.minimumDistance,
                        direction: replyDirection,
                        onChanged: handleReplySwipeChanged,
                        onEnded: handleReplySwipeEnded
                    )
                }
                .overlay(alignment: isCurrentUser ? .trailing : .leading) {
                    replyActionLabel
                        .offset(x: isCurrentUser ? 48 : -48)
                        .allowsHitTesting(false)
                }
                .offset(x: replySwipeOffset)
        } else {
            content()
        }
    }

    private var replyActionLabel: some View {
        let progress = min(abs(replySwipeOffset) / ThreadChatReplySwipeResolver.actionWidth, 1)
        return Image(systemName: "arrowshape.turn.up.left.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.paeoniaTextInverse)
            .frame(width: 44, height: 32)
            .background(.paeoniaAccentPrimary, in: Capsule())
            .scaleEffect(reduceMotion ? 1 : 0.7 + progress * 0.3)
            .opacity(replyActionOpacity)
            .accessibilityHidden(true)
    }

    private var replyActionOpacity: Double {
        min(abs(replySwipeOffset) / (ThreadChatReplySwipeResolver.actionWidth * 0.6), 1)
    }

    private func handleReplySwipeChanged(_ value: ThreadChatDragValue) {
        let offset = ThreadChatReplySwipeResolver.clampedOffset(
            horizontal: value.translation.width,
            vertical: value.translation.height,
            allowedDirection: replyDirection
        ) ?? 0
        replySwipeOffset = offset
        if ThreadChatReplySwipeResolver.crossedThreshold(offset: offset), !hasCrossedReplyThreshold {
            hasCrossedReplyThreshold = true
            PaeoniaHaptics.crossedActionThreshold()
        }
    }

    private func handleReplySwipeEnded(_ value: ThreadChatDragValue) {
        let finalOffset = replySwipeOffset
        let gaveFeedback = hasCrossedReplyThreshold
        hasCrossedReplyThreshold = false
        guard finalOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            replySwipeOffset = 0
        }
        // A second gesture can interrupt the spring. Commit the reply on release only.
        guard !value.isCancelled, ThreadChatReplySwipeResolver.outcome(
            offset: finalOffset,
            velocity: value.velocity.width,
            allowedDirection: replyDirection
        ) == .trigger else { return }
        if !gaveFeedback { PaeoniaHaptics.selection() }
        onReply?()
    }

    // MARK: - Frames

    /// Only the width of the reply gutter matters. Scrolling the list never changes it.
    @ViewBuilder
    private var payloadReader: some View {
        if isCurrentUser {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ThreadChatPayloadLeadingKey.self,
                    value: proxy.frame(in: .named(Self.rowSpace)).minX
                )
            }
        }
    }
}
