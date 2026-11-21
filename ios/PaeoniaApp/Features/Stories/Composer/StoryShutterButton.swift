import SwiftUI

/// The round white shutter button every camera app has. A tap takes a photo, and holding
/// it records a video. While a video records, a red ring fills over the longest video a
/// story takes and the disc turns into a red square. A lock shows on the left while the
/// finger holds, and sliding the finger onto it keeps the video recording after the finger
/// lifts. A tap on the shutter then stops it.
///
/// VoiceOver can't hold, so the button has an action that starts a video, and activating
/// it while a video records stops it.
struct StoryShutterButton: View {
    let shutter: StoryComposerModel.Shutter
    let isDisabled: Bool
    let onPressBegan: () -> Void
    let onPressEnded: () -> Void
    let onLock: () -> Void
    let onTakePhoto: () -> Void
    let onRecord: () -> Void
    let onStopRecording: () -> Void

    /// How far the finger has moved sideways, while it touches.
    @GestureState private var touchOffset: CGFloat?

    /// The camera app's shutter size.
    private static let size: CGFloat = 78
    private static let ringWidth: CGFloat = 4
    /// The disc shrinks this much while the photo is taken.
    private static let pressedScale: CGFloat = 0.85
    /// The red square is this much of the disc while a video records.
    private static let recordingScale: CGFloat = 0.5
    private static let maxDuration = Double(Story.maxVideoDurationMs) / 1_000
    /// The lock's center sits this far left of the shutter's center.
    private static let lockDistance: CGFloat = 104
    private static let lockSize: CGFloat = 44
    /// The finger locks the video once it reaches the lock's edge.
    private static let lockReach = lockDistance - lockSize / 2

    private var recordingStart: Date? {
        if case let .recording(since, _) = shutter { since } else { nil }
    }

    private var isHeldRecording: Bool {
        if case .recording(_, isLocked: false) = shutter { true } else { false }
    }

    /// How far the red square follows the finger toward the lock.
    private var slide: CGFloat {
        guard isHeldRecording, let touchOffset else { return 0 }
        return min(max(touchOffset, -Self.lockDistance), 0)
    }

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(.white.opacity(recordingStart == nil ? 1 : 0.5), lineWidth: Self.ringWidth)
            if let recordingStart {
                recordingRing(since: recordingStart)
            }
            // The disc sits inside the ring with a gap as wide as the ring.
            RoundedRectangle(cornerRadius: recordingStart == nil ? Self.size / 2 : PaeoniaRadius.radius8)
                .fill(recordingStart == nil ? .white : .paeoniaError)
                .padding(Self.ringWidth * 2)
                .scaleEffect(discScale)
                .offset(x: slide)
        }
        .frame(width: Self.size, height: Self.size)
        .background(alignment: .center) {
            if isHeldRecording {
                lock
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .contentShape(Circle())
        .shadow(color: .black.opacity(ThoughtBubbleMetrics.shadowOpacity), radius: PaeoniaSpacing.space8)
        .animation(PaeoniaMotion.buttonPress, value: shutter)
        .gesture(
            // Global, so the offset is the finger's own and not moved by the disc following it.
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($touchOffset) { value, offset, _ in offset = value.translation.width }
        )
        .onChange(of: touchOffset != nil) { _, touching in
            touching ? onPressBegan() : onPressEnded()
        }
        // Also when the video starts, for a finger that reached the lock before it did.
        .onChange(of: touchOffset) { lockIfReached() }
        .onChange(of: isHeldRecording) { lockIfReached() }
        .allowsHitTesting(!isDisabled)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(recordingStart == nil ? .storiesComposerTakePhoto : .storiesComposerStopRecording))
        .accessibilityAction {
            if recordingStart == nil { onTakePhoto() } else { onStopRecording() }
        }
        .accessibilityActions {
            if recordingStart == nil {
                Button(action: onRecord) { Text(.storiesComposerRecordVideo) }
            }
        }
        .accessibilityIdentifier("story.composer.shutter")
    }

    private var discScale: CGFloat {
        switch shutter {
        case .recording: Self.recordingScale
        case .pressed, .takingPhoto, .startingVideo: Self.pressedScale
        case .idle: 1
        }
    }

    private func lockIfReached() {
        if isHeldRecording, let touchOffset, touchOffset <= -Self.lockReach {
            onLock()
        }
    }

    /// Where the finger slides to keep recording. It fills in as the finger comes near.
    private var lock: some View {
        let progress = min(-slide / Self.lockReach, 1)
        return ZStack {
            Image(systemName: "lock.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: Self.lockSize, height: Self.lockSize)
                .background(StoryViewfinder.controlBackdrop, in: Circle())
                .scaleEffect(1 + 0.2 * progress)
                .offset(x: -Self.lockDistance)
            // Halfway between the shutter's edge and the lock's.
            Image(systemName: "chevron.left")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white.opacity(1 - progress))
                .offset(x: -(Self.size / 2 + Self.lockReach) / 2)
        }
        .accessibilityHidden(true)
    }

    private func recordingRing(since start: Date) -> some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(start)
            Circle()
                .inset(by: Self.ringWidth / 2)
                .trim(from: 0, to: min(max(elapsed / Self.maxDuration, 0), 1))
                .stroke(.paeoniaError, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityHidden(true)
    }
}
