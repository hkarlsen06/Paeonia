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
    let onPressEnded: (_ cancelled: Bool) -> Void
    let onLock: () -> Void
    let onTakePhoto: () -> Void
    let onRecord: () -> Void
    let onStopRecording: () -> Void

    /// How far the finger has moved sideways, while it touches.
    @State private var touchOffset: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    /// The camera app's shutter size.
    private static let size: CGFloat = 78
    /// Touches this far outside the ring still land on it. As wide as the gap to the zoom
    /// slider above, so the two never overlap.
    private static let touchMargin: CGFloat = 16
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
                .fill(recordingStart == nil ? .white : .paeoniaRecording)
                .padding(Self.ringWidth * 2)
                .scaleEffect(discScale)
                .offset(x: slide)
        }
        .frame(width: Self.size, height: Self.size)
        .background(alignment: .center) {
            if isHeldRecording {
                lock
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
        }
        // A finger that lands just outside the ring still takes the photo, instead of
        // focusing the picture behind it.
        .padding(Self.touchMargin)
        .contentShape(Circle())
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: PaeoniaSpacing.space8)
        .opacity(isDisabled ? 0.45 : 1)
        .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: shutter)
        .gesture(ShutterTouch(
            // VoiceOver can pass its double tap on as a touch long enough to start a video. It has
            // its own actions below for a photo and a video.
            isEnabled: !isVoiceOverOn,
            onBegan: onPressBegan, onChange: { touchOffset = $0 }, onEnded: onPressEnded
        ))
        // Also when the video starts, for a finger that reached the lock before it did.
        .onChange(of: touchOffset) { lockIfReached() }
        .onChange(of: isHeldRecording) { lockIfReached() }
        .allowsHitTesting(!isDisabled)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(recordingStart == nil ? .storiesComposerTakePhoto : .storiesComposerStopRecording))
        .accessibilityAction {
            guard !isDisabled else { return }
            if recordingStart == nil { onTakePhoto() } else { onStopRecording() }
        }
        .accessibilityActions {
            if !isDisabled, recordingStart == nil {
                Button(action: onRecord) { Text(.storiesComposerRecordVideo) }
            }
        }
        .disabled(isDisabled)
        .accessibilityIdentifier("story.composer.shutter")
        // The margin takes touches without taking room, so the shutter sits where it did.
        .padding(-Self.touchMargin)
    }

    private var discScale: CGFloat {
        switch shutter {
        case .recording: Self.recordingScale
        case .pressed, .takingPhoto, .startingVideo: reduceMotion ? 1 : Self.pressedScale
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
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.lockSize, height: Self.lockSize)
                .background(StoryViewfinder.controlBackdrop, in: Circle())
                .scaleEffect(reduceMotion ? 1 : 1 + 0.2 * progress)
                .offset(x: -Self.lockDistance)
            // Halfway between the shutter's edge and the lock's.
            Image(systemName: "chevron.left")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(1 - progress))
                .offset(x: -(Self.size / 2 + Self.lockReach) / 2)
        }
        .accessibilityHidden(true)
    }

    private func recordingRing(since start: Date) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let elapsed = context.date.timeIntervalSince(start)
            Circle()
                .inset(by: Self.ringWidth / 2)
                .trim(from: 0, to: min(max(elapsed / Self.maxDuration, 0), 1))
                .stroke(.paeoniaRecording, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityHidden(true)
    }
}

/// Follows the finger on the shutter from the moment it lands until it lifts, as its
/// sideways offset. A SwiftUI drag saw the finger about 0.76 s late in the composer, so
/// the disc took that long to press and a video that long to start.
private struct ShutterTouch: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onBegan: () -> Void
    let onChange: (CGFloat?) -> Void
    let onEnded: (_ cancelled: Bool) -> Void

    final class Start {
        var x: CGFloat = 0
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Start {
        Start()
    }

    func makeUIGestureRecognizer(context _: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.isEnabled = isEnabled
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context _: Context) {
        press.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        // In the window, so the offset is the finger's own and not moved by the disc
        // following it.
        let x = press.location(in: nil).x
        switch press.state {
        case .began:
            context.coordinator.x = x
            onChange(0)
            onBegan()
        case .changed:
            onChange(x - context.coordinator.x)
        case .ended, .cancelled, .failed:
            onChange(nil)
            onEnded(press.state != .ended)
        default:
            break
        }
    }
}
