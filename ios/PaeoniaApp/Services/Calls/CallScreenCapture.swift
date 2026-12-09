@preconcurrency import LiveKitWebRTC

#if canImport(ScreenCaptureKit)
import CoreMedia
import ImageIO
import os
import ScreenCaptureKit
import Synchronization

/// This phone's whole screen, other apps included, while the person shares it during a call.
/// ScreenCaptureKit captures it inside the app and the frames go to the call's screen video source.
///
/// Only the system's picker can start a share, so `start()` shows it and sharing begins once the
/// person chooses there. The stream keeps running while Paeonia is in the background because the
/// app declares the `screen-capture` background mode.
final class CallScreenCapture {
    /// `starting` once the person picked, `on` once the stream runs, and `off` when a share stops or
    /// could not start, with what the call should say about it unless the person stopped it themselves.
    var onShareChange: ((CallScreenShare, CallShareNotice?) -> Void)?
    /// Each change in how this phone lies from the screen it shares, which the partner's screen offers to
    /// turn the share by. iOS doesn't tell a background app whether the app on screen is drawn sideways, so
    /// a phone on its side may show an upright app, and the share goes unturned (`docs/features/calling.md`).
    var onSideways: ((CallShareSideways) -> Void)?

    private enum Phase {
        case idle
        /// The system's picker is up. It can close without telling the app, so a new `start()`
        /// shows it again.
        case picking
        case starting(SCStream)
        case sharing(SCStream)

        var hasStream: Bool {
            switch self {
            case .idle, .picking: false
            case .starting, .sharing: true
            }
        }
    }

    private var phase = Phase.idle {
        didSet { CallHoldSensor.shared.setUsed(phase.hasStream, by: .screen) }
    }
    private let frames: CallScreenFrames
    /// Gives up on a stream whose start has not ended by then (`picked`).
    private var startLimit: Task<Void, Never>?

    /// Starting a stream takes a moment, so one that takes this long is stuck.
    private static let longestStart: Duration = .seconds(10)

    init(source: LKRTCVideoSource) {
        frames = CallScreenFrames(source: source)
        frames.capture = self
    }

    /// What ScreenCaptureKit has handed this app's shares so far, for the call's stats. One picker
    /// serves the whole app, so one share runs at a time.
    static var captured: CallStatsSample.Captured {
        CallScreenFrames.captured
    }

    func start() {
        let picker = SCContentSharingPicker.shared
        switch phase {
        case .starting, .sharing:
            return
        case .idle:
            guard picker.isAvailable else {
                onShareChange?(.off, .unavailable)
                return
            }
            // One picker serves the whole app, and while it is active system UI can hand the app
            // a share too, so it is active only while it is up.
            picker.add(frames)
            picker.isActive = true
            phase = .picking
        case .picking:
            break
        }
        picker.present()
    }

    /// Stops the share, and says `notice` about it when one ran or was starting.
    func stop(notice: CallShareNotice? = nil) {
        let previous = phase
        phase = .idle
        startLimit?.cancel()
        startLimit = nil
        releasePicker()
        frames.gate.stopResending()
        CallScreenAudio.shared.stop()
        switch previous {
        case .idle, .picking:
            break
        case let .starting(stream), let .sharing(stream):
            stream.stopCapture(completionHandler: nil)
            onShareChange?(.off, notice)
        }
    }

    /// The most frames a second WebRTC gets of the screen (`CallVideoLimits`).
    func setMaxFramesPerSecond(_ rate: Int) {
        frames.gate.setMaxFramesPerSecond(rate)
    }

    fileprivate func picked(_ filter: SCContentFilter) {
        guard case .picking = phase else { return }
        releasePicker()
        frames.forgetSideways()
        let stream = SCStream(filter: filter, configuration: Self.configuration(for: filter), delegate: frames)
        do {
            try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.gate.queue)
            try stream.addStreamOutput(frames, type: .audio, sampleHandlerQueue: frames.audioQueue)
        } catch {
            phase = .idle
            onShareChange?(.off, .didNotStart)
            return
        }
        phase = .starting(stream)
        onShareChange?(.starting, nil)
        let started = ObjectIdentifier(stream)
        startLimit = Task { [weak self] in
            try? await Task.sleep(for: Self.longestStart)
            guard !Task.isCancelled, let self, case let .starting(current) = phase, ObjectIdentifier(current) == started
            else { return }
            CallStatsLog.note("screen share: the stream did not start within \(Self.longestStart)")
            stop(notice: .didNotStart)
        }
        Task {
            do {
                try await stream.startCapture()
            } catch {
                if case let .starting(current) = phase, current === stream {
                    CallStatsLog.note("screen share did not start: \(error.localizedDescription)")
                    phase = .idle
                    startLimit?.cancel()
                    startLimit = nil
                    onShareChange?(.off, .didNotStart)
                }
                return
            }
            guard case let .starting(current) = phase, current === stream else {
                // Stopped while it started, and a stop before the start ends can be lost.
                try? await stream.stopCapture()
                return
            }
            phase = .sharing(stream)
            startLimit?.cancel()
            startLimit = nil
            frames.gate.startResending()
            onShareChange?(.on, nil)
        }
    }

    func holdChanged() {
        guard phase.hasStream else { return }
        frames.holdChanged()
    }

    fileprivate func sidewaysChanged(_ sideways: CallShareSideways) {
        guard phase.hasStream else { return }
        onSideways?(sideways)
    }

    /// The person closed the picker without picking, or it could not show (`failed`).
    fileprivate func pickerClosed(failed: Bool) {
        guard case .picking = phase else { return }
        phase = .idle
        releasePicker()
        if failed { onShareChange?(.off, .didNotStart) }
    }

    /// The system stopped the stream. The person ending the share from the system's indicator needs no word
    /// about it, and any other reason does.
    fileprivate func streamStopped(_ stream: SCStream, error: any Error) {
        switch phase {
        case let .starting(current) where current === stream, let .sharing(current) where current === stream:
            let byPerson = (error as? SCStreamError)?.code == .userStopped
            CallStatsLog.note("screen share stopped by the system: \(error.localizedDescription)")
            stop(notice: byPerson ? nil : .stopped)
        default:
            break
        }
    }

    private func releasePicker() {
        let picker = SCContentSharingPicker.shared
        picker.isActive = false
        picker.remove(frames)
    }

    /// The screen's own shape, with at most as many pixels as 1280x720, which is 652 by 1412 on a
    /// phone whose screen is 1179 by 2556. That is under half of 1080p's pixels, so the encoder
    /// has room for 30 frames a second, and text stays readable on the partner's phone. iOS
    /// captures at the screen's full size otherwise, which is 3.8 million pixels on a large iPhone.
    private static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        // The shared apps' sound, without Paeonia's, which plays the partner's voice.
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = CallScreenAudio.sampleRate
        configuration.channelCount = CallScreenAudio.channelCount
        let width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        guard width > 0, height > 0 else { return configuration }
        let scale = min(1, (maxPixels / (width * height)).squareRoot())
        configuration.width = evenPixels(width * scale)
        configuration.height = evenPixels(height * scale)
        return configuration
    }

    private static let maxPixels: CGFloat = 1_280 * 720

    /// Video encoders take only even sizes.
    private static func evenPixels(_ value: CGFloat) -> Int {
        Int(value / 2) * 2
    }
}

/// ScreenCaptureKit's callbacks, which arrive on its own threads. Frames go to WebRTC through
/// `gate` on `queue`, and the rest moves to the main thread.
private nonisolated final class CallScreenFrames: NSObject, SCStreamOutput, SCStreamDelegate,
    SCContentSharingPickerObserver, @unchecked Sendable {
    let gate: CallFrameGate
    /// The shared apps' sound, which goes to `CallScreenAudio`.
    let audioQueue = DispatchQueue(label: "no.paeonia.call-screen-audio", qos: .userInteractive)
    /// Set and read on the main thread only.
    nonisolated(unsafe) weak var capture: CallScreenCapture?

    /// Atomic so the stats can read them on the main thread without making the gate's queue wait.
    private static let picturesCaptured = Atomic(0)
    private static let pixelFormat = Atomic<OSType>(0)
    /// The last sideways reported to `capture`, so only a change goes to the main thread.
    private let sideways = Mutex(CallShareSideways())
    /// The last picture was an upright one that ScreenCaptureKit left unturned, so how the phone lies decides.
    private let lastIsUnturned = Atomic(false)

    init(source: LKRTCVideoSource) {
        gate = CallFrameGate(
            source: source, queue: DispatchQueue(label: "no.paeonia.call-screen", qos: .userInteractive))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            return CallScreenAudio.shared.play(sampleBuffer)
        }
        guard type == .screen, let picture = Self.picture(from: sampleBuffer) else { return }
        lastIsUnturned.store(picture.isUnturned, ordering: .relaxed)
        report(picture.sideways)
        Self.picturesCaptured.add(1, ordering: .relaxed)
        if Self.pixelFormat.load(ordering: .relaxed) == 0 {
            Self.pixelFormat.store(CVPixelBufferGetPixelFormatType(picture.buffer.pixelBuffer), ordering: .relaxed)
        }
        gate.take(picture.buffer, rotation: picture.rotation)
    }

    /// A new share starts with none, so its first sideways frame reports.
    func forgetSideways() {
        sideways.withLock { $0 = CallShareSideways() }
        lastIsUnturned.store(false, ordering: .relaxed)
    }

    /// How the phone lies changed. A still screen sends no new picture, so the partner hears it from here, on the
    /// frames' queue, so a picture on its way can't come between the check and the report.
    func holdChanged() {
        gate.queue.async {
            guard self.lastIsUnturned.load(ordering: .relaxed) else { return }
            self.report(Self.sideways(isUpright: true))
        }
    }

    private func report(_ new: CallShareSideways) {
        let changed = sideways.withLock { old in
            defer { old = new }
            return old != new
        }
        guard changed else { return }
        onMain { $0.sidewaysChanged(new) }
    }

    static var captured: CallStatsSample.Captured {
        let format = pixelFormat.load(ordering: .relaxed)
        return CallStatsSample.Captured(
            frames: picturesCaptured.load(ordering: .relaxed),
            pixelFormat: format == 0 ? nil : Self.fourCharacters(format)
        )
    }

    /// `420f` for full-range 4:2:0, `BGRA` for 32-bit color. A code with an unprintable byte
    /// shows in hexadecimal.
    private static func fourCharacters(_ code: OSType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }), let text = String(bytes: bytes, encoding: .ascii)
        else {
            return String(code, radix: 16)
        }
        return text
    }

    /// A picture of the screen, turned as ScreenCaptureKit marks it, and how the phone lies from it.
    private struct Picture {
        let buffer: LKRTCCVPixelBuffer
        let rotation: LKRTCVideoRotation
        let sideways: CallShareSideways
        var isUnturned = false
    }

    /// Frames that only say the screen did not change carry no picture.
    private static func picture(from sampleBuffer: CMSampleBuffer) -> Picture? {
        guard let attachments = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first,
            let status = (attachments[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:)),
            status == .complete || status == .started,
            let pixelBuffer = sampleBuffer.imageBuffer
        else {
            return nil
        }
        let picture = LKRTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let marked = attachments[.videoOrientation] as? UInt32
        #if DEBUG
        noteFrameInfo(attachments, pixelBuffer)
        #endif
        if let orientation = marked.flatMap(CGImagePropertyOrientation.init), orientation != .up {
            return Picture(buffer: picture, rotation: rotation(for: orientation), sideways: CallShareSideways())
        }
        // ScreenCaptureKit leaves a turned iPhone's screen unturned (2026-11-29), and gravity can't tell an app
        // drawn sideways from a person lying on their side with an upright one, so the partner decides, unless the
        // face says (`CallShareSideways`). A frame already in the screen's turned shape needs no turn.
        let isUpright = CVPixelBufferGetHeight(pixelBuffer) > CVPixelBufferGetWidth(pixelBuffer)
        return Picture(buffer: picture, rotation: ._0, sideways: sideways(isUpright: isUpright), isUnturned: isUpright)
    }

    private static func sideways(isUpright: Bool) -> CallShareSideways {
        guard isUpright else { return CallShareSideways() }
        let (hold, isFaces) = CallHoldSensor.screenHold
        return CallShareSideways(turn: hold.turn, isFaces: isFaces)
    }

    /// Logs, under `CallStats` at a level a phone keeps, each change in what ScreenCaptureKit attaches
    /// to a frame besides its time and status, with the buffer's size and the way gravity holds the
    /// phone. It is to learn whether anything tells a landscape app on screen from a person lying on
    /// their side with a portrait one (2026-12-01).
    private static func noteFrameInfo(_ attachments: [SCStreamFrameInfo: Any], _ pixelBuffer: CVPixelBuffer) {
        // The iOS SDK marks `.dirtyRects` unavailable, though frames still carry it.
        let skipped: Set<String> = [
            SCStreamFrameInfo.displayTime.rawValue, SCStreamFrameInfo.status.rawValue, "SCStreamUpdateFrameDirtyRects",
        ]
        let info = attachments
            .filter { !skipped.contains($0.key.rawValue) }
            .map { "\($0.key.rawValue)=\(String(describing: $0.value).replacingOccurrences(of: "\n", with: " "))" }
            .sorted()
            .joined(separator: ", ")
        let line = "\(CVPixelBufferGetWidth(pixelBuffer))x\(CVPixelBufferGetHeight(pixelBuffer)), "
            + "gravity \(CallHoldSensor.screenHold.hold), \(info.isEmpty ? "nothing else attached" : info)"
        let changed = lastFrameInfo.withLock { last in
            guard last != line else { return false }
            last = line
            return true
        }
        guard changed else { return }
        log.notice("screen orientation probe: \(line, privacy: .public)")
    }

    private static let lastFrameInfo = Mutex("")
    private static let log = Logger(subsystem: "no.paeonia.app", category: "CallStats")

    /// The turns LiveKit applies to ReplayKit's frames, which carry the same orientation values.
    private static func rotation(for orientation: CGImagePropertyOrientation) -> LKRTCVideoRotation {
        switch orientation {
        case .left: ._90
        case .down: ._180
        case .right: ._270
        default: ._0
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        nonisolated(unsafe) let stream = stream
        onMain { $0.streamStopped(stream, error: error) }
    }

    func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        nonisolated(unsafe) let filter = filter
        onMain { $0.picked(filter) }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        onMain { $0.pickerClosed(failed: false) }
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        onMain { $0.pickerClosed(failed: true) }
    }

    private func onMain(_ body: @escaping @MainActor (CallScreenCapture) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let capture = self.capture {
                    body(capture)
                }
            }
        }
    }
}
#else
/// The simulator's SDK has no ScreenCaptureKit, so a share never starts there.
final class CallScreenCapture {
    var onShareChange: ((CallScreenShare, CallShareNotice?) -> Void)?
    var onSideways: ((CallShareSideways) -> Void)?

    static let captured = CallStatsSample.Captured()

    init(source _: LKRTCVideoSource) {}

    func setMaxFramesPerSecond(_: Int) {}

    func holdChanged() {}

    func start() {
        onShareChange?(.off, .unavailable)
    }

    func stop(notice _: CallShareNotice? = nil) {}
}
#endif
