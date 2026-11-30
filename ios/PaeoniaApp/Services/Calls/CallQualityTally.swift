import Foundation

/// What this phone measured about one call's connection. The engine feeds it the call's phases
/// and the samples `CallStatsLog` reads, and turns it into the report the phone sends when the
/// call ends (`calls:report_call_quality`).
nonisolated struct CallQualityTally: Sendable {
    /// When this phone knew the call was answered: the person's tap on the answering phone, or
    /// the server's answer on the caller's. A caller that connects before the server says so
    /// counts no time.
    private var answeredAt: ContinuousClock.Instant?
    /// Whether the person answered on a locked phone. Only the phone that answered knows.
    private var answeredOnLockedPhone: Bool?
    private var audioActivatedAt: ContinuousClock.Instant?
    private var firstSound: [CallSoundMoment: ContinuousClock.Instant] = [:]
    private var answerToConnected: Duration?
    /// The phones reached each other at least once.
    private var hasConnected = false
    private var reconnects = 0
    private var reconnectingSince: ContinuousClock.Instant?
    private var reconnecting = Duration.zero
    private var longestReconnect = Duration.zero
    /// The phone moved to another network and the call started a new connection on it.
    private var networkChanges = 0
    private var roundTripSeconds: [Double] = []
    private var path: CallMediaPath?
    /// Reset when the connection drops, so the gap is not counted as video.
    private var previous: CallStatsSample?
    private var latest: CallStatsSample?
    private var videoSent = CallByRole(repeating: SentVideoTally())
    /// ScreenCaptureKit's pictures per second in each interval the screen sent.
    private var screenCapturedPerSecond: [Double] = []
    private var screenPixelFormat: String?
    private var videoReceived = CallByRole(repeating: ReceivedVideoTally())
    private var videoReceivedSeconds = 0.0
    private var hottest = ProcessInfo.ThermalState.nominal
    private var partnerAudio = CallReceivedAudioTally()
    private var power = CallPowerTally()
    private var microphone: CallMicrophoneModes?
    /// From the camera's newest start or stop.
    private var cameraEffects: CallCameraEffects?

    /// The milliseconds from the answer to the first connection, once the call has connected.
    var answerToConnectedMilliseconds: Int? {
        answerToConnected.map { Int(($0 / .milliseconds(1)).rounded()) }
    }

    /// Keeps the first answer only. `onLockedPhone` is nil on the caller's phone.
    mutating func noteAnswer(at instant: ContinuousClock.Instant, onLockedPhone: Bool? = nil) {
        if answeredAt == nil {
            answeredAt = instant
            answeredOnLockedPhone = onLockedPhone
        }
    }

    /// Keeps the system's first activation of the call's audio.
    mutating func noteAudioActivated(at instant: ContinuousClock.Instant) {
        audioActivatedAt = audioActivatedAt ?? instant
    }

    mutating func noteSound(_ moment: CallSoundMoment, at instant: ContinuousClock.Instant) {
        firstSound[moment] = firstSound[moment] ?? instant
    }

    mutating func noteNetworkChange() {
        networkChanges += 1
    }

    mutating func notePower(_ state: CallPowerState, at instant: ContinuousClock.Instant) {
        power.note(state, at: instant)
    }

    mutating func noteCameraEffects(_ effects: CallCameraEffects) {
        cameraEffects = effects
    }

    /// One line about the first sound for the `CallStats` log, once the partner's voice played.
    var firstSoundLine: String? {
        guard let played = milliseconds(toFirst: .played) else { return nil }
        func show(_ value: Int?) -> String {
            value.map { "\($0) ms" } ?? "-"
        }
        let lock = switch answeredOnLockedPhone {
        case true?: ", answered on a locked phone"
        case false?: ", answered unlocked"
        case nil: ""
        }
        return "partner heard \(played) ms after the answer: audio on \(show(millisecondsToAudioActivated))"
            + ", recording \(show(milliseconds(toFirst: .recording))), sent \(show(milliseconds(toFirst: .sent)))"
            + ", received \(show(milliseconds(toFirst: .received)))\(lock)"
    }

    /// From the answer, or nil before either happened. A moment before the answer counts no time,
    /// like a caller's audio, which the system turns on as the call starts.
    private func milliseconds(from answer: ContinuousClock.Instant?, to instant: ContinuousClock.Instant?) -> Int? {
        guard let answer, let instant else { return nil }
        return Int((max(instant - answer, .zero) / .milliseconds(1)).rounded())
    }

    private func milliseconds(toFirst moment: CallSoundMoment) -> Int? {
        milliseconds(from: answeredAt, to: firstSound[moment])
    }

    private var millisecondsToAudioActivated: Int? {
        milliseconds(from: answeredAt, to: audioActivatedAt)
    }

    mutating func noteChange(from previousPhase: CallPhase, to phase: CallPhase, at instant: ContinuousClock.Instant) {
        if previousPhase == .ringing, phase == .connecting || phase.isActive {
            noteAnswer(at: instant)
        }
        if case .active = phase {
            // A call that rejoined a running one first connects from reconnecting, with no answer here.
            if !hasConnected, !previousPhase.isReconnecting {
                answerToConnected = instant - (answeredAt ?? instant)
            }
            hasConnected = true
        }
        if let reconnectingSince, !phase.isReconnecting {
            reconnecting += instant - reconnectingSince
            longestReconnect = max(longestReconnect, instant - reconnectingSince)
            self.reconnectingSince = nil
        }
        if phase.isReconnecting, !previousPhase.isReconnecting {
            reconnects += 1
            reconnectingSince = instant
            previous = nil
        }
    }

    mutating func add(_ sample: CallStatsSample, thermalState: ProcessInfo.ThermalState) {
        noteHeat(thermalState)
        if let seconds = sample.roundTripSeconds {
            roundTripSeconds.append(seconds)
        }
        path = sample.mediaPath ?? path
        partnerAudio.add(sample)
        microphone = sample.microphone ?? microphone
        if let previous {
            let elapsed = max(sample.seconds - previous.seconds, 0)
            for role in CallVideoRole.allCases {
                let didSend = videoSent[role].add(sample.video[role], since: previous.video[role], elapsed: elapsed)
                if didSend, role == .screen, elapsed > 0 {
                    screenCapturedPerSecond.append(
                        Double(sample.screenCaptured.frames - previous.screenCaptured.frames) / elapsed
                    )
                    screenPixelFormat = sample.screenCaptured.pixelFormat ?? screenPixelFormat
                }
                videoReceived[role].add(sample.partnerVideo[role], since: previous.partnerVideo[role], elapsed: elapsed)
            }
            if sample.videoReceived.bytesReceived > previous.videoReceived.bytesReceived {
                videoReceivedSeconds += elapsed
            }
        }
        previous = sample
        latest = sample
    }

    mutating func noteHeat(_ thermalState: ProcessInfo.ThermalState) {
        if thermalState.rawValue > hottest.rawValue {
            hottest = thermalState
        }
    }

    // One line per field of the report.
    // swiftlint:disable function_body_length
    /// `instant` is when the call ended here, which closes the time in the last power state.
    func report(endReason: CallEndReason, appBuild: String, at instant: ContinuousClock.Instant) -> CallQualityReport {
        var power = power
        power.finish(at: instant)
        return CallQualityReport(
            endReason: CallQualityReport.EndReason(endReason),
            answered: answeredAt != nil || hasConnected,
            answeredOnLockedPhone: answeredOnLockedPhone,
            answerToAudioActivatedMilliseconds: millisecondsToAudioActivated,
            answerToRecordingMilliseconds: milliseconds(toFirst: .recording),
            answerToAudioSentMilliseconds: milliseconds(toFirst: .sent),
            answerToAudioReceivedMilliseconds: milliseconds(toFirst: .received),
            answerToAudioPlayedMilliseconds: milliseconds(toFirst: .played),
            mediaConnected: hasConnected,
            answerToConnectedMilliseconds: answerToConnectedMilliseconds,
            path: path.map { $0 == .direct ? .direct : .turn },
            reconnects: reconnects,
            reconnectingSeconds: Self.tenths(reconnecting),
            longestReconnectSeconds: Self.tenths(longestReconnect),
            networkChanges: networkChanges,
            pathSwitches: partnerAudio.hasSamples ? partnerAudio.pathSwitches : nil,
            networkTypes: partnerAudio.reportedNetworkTypes,
            audioInterruptions: partnerAudio.hasSamples ? partnerAudio.interruptions : nil,
            audioInterruptionMilliseconds: partnerAudio.hasSamples
                ? Int((partnerAudio.interruptionSeconds * 1_000).rounded())
                : nil,
            audioConcealedPercent: partnerAudio.concealedPercent.map(Self.oneDecimal),
            medianRoundTripMilliseconds: Self.median(roundTripSeconds).map { ($0 * 1_000).rounded() },
            audioLossPercent: latest?.audioReceived.lossPercent.map(Self.oneDecimal),
            videoLossPercent: latest?.videoReceived.lossPercent.map(Self.oneDecimal),
            videoReceivedSeconds: videoReceivedSeconds.rounded(),
            hottestThermalState: CallQualityReport.Heat(hottest),
            thermalSeconds: CallQualityReport.ThermalSeconds(power.secondsPerHeat),
            secondsUntilSerious: power.untilSerious.map { ($0 / .seconds(1)).rounded() },
            batteryStartPercent: power.batteryAtStart.map(Self.percent),
            batteryEndPercent: power.batteryAtEnd.map(Self.percent),
            unpluggedSeconds: power.unpluggedSeconds?.rounded(),
            lowPowerMode: power.hadLowPowerMode,
            microphoneModePreferred: microphone.map { CallQualityReport.MicrophoneMode($0.preferred) },
            microphoneModeActive: microphone.map { CallQualityReport.MicrophoneMode($0.active) },
            cameraEffectsSupported: cameraEffects?.supported,
            cameraEffectsActive: cameraEffects?.active,
            appBuild: appBuild,
            videoSent: CallQualityReport.ByRole { videoSent[$0].report },
            videoReceived: CallQualityReport.ByRole { videoReceived[$0].report },
            screenCapturedFramesPerSecond: Self.median(screenCapturedPerSecond).map(Self.oneDecimal),
            screenPixelFormat: screenPixelFormat,
            encoderResets: latest?.encoderTrouble.resets,
            encoderFailedFrames: latest?.encoderTrouble.failedFrames,
            encoderDroppedFrames: latest?.encoderTrouble.droppedFrames
        )
    }
    // swiftlint:enable function_body_length

    fileprivate static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    fileprivate static func oneDecimal(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    private static func tenths(_ duration: Duration) -> Double {
        (duration / .milliseconds(100)).rounded() / 10
    }

    /// iOS gives the battery in steps of 5%.
    private static func percent(_ level: Float) -> Int {
        Int((level * 100).rounded())
    }
}

/// What one video stream this phone sends did in the intervals between samples in which it sent.
private nonisolated struct SentVideoTally: Sendable {
    var seconds = 0.0
    /// Each interval's frames over its seconds, from WebRTC's counters: those it encoded, and
    /// those that went into it for the encoder.
    var framesPerSecond: [Double] = []
    var widths: [Double] = []
    var heights: [Double] = []
    var sourceFramesPerSecond: [Double] = []
    /// Seconds per limit from WebRTC's `qualityLimitationDurations`, and samples per limit for
    /// when WebRTC leaves those out.
    var secondsPerLimit: [CallQualityReport.Limit: Double] = [:]
    var samplesPerLimit: [CallQualityReport.Limit: Double] = [:]
    var framesEncoded = 0
    var encodeSeconds = 0.0
    var keyFramesEncoded = 0
    var qpSum = 0
    var encoderImplementation: String?
    var isPowerEfficientEncoder: Bool?

    var limits: CallQualityReport.Limits? {
        CallQualityReport.Limits(secondsPerLimit) ?? CallQualityReport.Limits(samplesPerLimit)
    }

    var encodeMilliseconds: Double? {
        CallStatsSample.millisecondsPerFrame(seconds: encodeSeconds, frames: framesEncoded)
    }

    var averageQuantizer: Double? {
        framesEncoded > 0 ? Double(qpSum) / Double(framesEncoded) : nil
    }

    var keyFramesPerMinute: Double? {
        seconds > 0 ? Double(keyFramesEncoded) / seconds * 60 : nil
    }

    /// Nil while the stream never sent.
    var report: CallQualityReport.SentVideo? {
        guard seconds > 0 else { return nil }
        return CallQualityReport.SentVideo(
            seconds: seconds.rounded(),
            fps: CallQualityTally.median(framesPerSecond).map(CallQualityTally.oneDecimal),
            sourceFps: CallQualityTally.median(sourceFramesPerSecond).map(CallQualityTally.oneDecimal),
            width: CallQualityTally.median(widths).map { Int($0.rounded()) },
            height: CallQualityTally.median(heights).map { Int($0.rounded()) },
            limits: limits,
            encodeMilliseconds: encodeMilliseconds.map(CallQualityTally.oneDecimal),
            quantizer: averageQuantizer.map(CallQualityTally.oneDecimal),
            keyFramesPerMinute: keyFramesPerMinute.map(CallQualityTally.oneDecimal),
            encoder: encoderImplementation,
            powerEfficientEncoder: isPowerEfficientEncoder
        )
    }

    /// Returns whether the stream sent since `before`.
    @discardableResult
    mutating func add(
        _ now: CallStatsSample.SentVideo,
        since before: CallStatsSample.SentVideo,
        elapsed: Double
    ) -> Bool {
        guard now.sent.bytesSent > before.sent.bytesSent else { return false }
        seconds += elapsed
        if elapsed > 0, let frames = now.framesEncoded(since: before) {
            framesPerSecond.append(Double(frames) / elapsed)
        }
        if elapsed > 0, let frames = now.sourceFrames(since: before) {
            sourceFramesPerSecond.append(Double(frames) / elapsed)
        }
        if let width = now.frameWidth, let height = now.frameHeight {
            widths.append(Double(width))
            heights.append(Double(height))
        }
        if let reason = now.qualityLimitation {
            samplesPerLimit[CallQualityReport.Limit(reason), default: 0] += 1
        }
        for (reason, total) in now.limitationSeconds {
            secondsPerLimit[CallQualityReport.Limit(reason), default: 0] +=
                max(total - (before.limitationSeconds[reason] ?? 0), 0)
        }
        let frames = now.framesEncoded - before.framesEncoded
        if frames > 0 {
            framesEncoded += frames
            encodeSeconds += max(now.encodeSeconds - before.encodeSeconds, 0)
            qpSum += max(now.qpSum - before.qpSum, 0)
        }
        keyFramesEncoded += max(now.keyFramesEncoded - before.keyFramesEncoded, 0)
        encoderImplementation = now.encoderImplementation ?? encoderImplementation
        isPowerEfficientEncoder = now.isPowerEfficientEncoder ?? isPowerEfficientEncoder
        return true
    }
}

/// What this phone received of one of the partner's video streams in the intervals in which it arrived.
private nonisolated struct ReceivedVideoTally: Sendable {
    var seconds = 0.0
    /// Each interval's decoded frames over its seconds.
    var framesPerSecond: [Double] = []
    var framesDropped = 0
    var freezes = 0
    var framesDecoded = 0
    var decodeSeconds = 0.0

    var decodeMilliseconds: Double? {
        CallStatsSample.millisecondsPerFrame(seconds: decodeSeconds, frames: framesDecoded)
    }

    /// Nil while the stream never arrived.
    var report: CallQualityReport.ReceivedVideo? {
        guard seconds > 0 else { return nil }
        return CallQualityReport.ReceivedVideo(
            seconds: seconds.rounded(),
            fps: CallQualityTally.median(framesPerSecond).map(CallQualityTally.oneDecimal),
            framesDropped: framesDropped,
            freezes: freezes,
            decodeMilliseconds: decodeMilliseconds.map(CallQualityTally.oneDecimal)
        )
    }

    mutating func add(
        _ now: CallStatsSample.ReceivedVideo,
        since before: CallStatsSample.ReceivedVideo,
        elapsed: Double
    ) {
        guard now.bytesReceived > before.bytesReceived else { return }
        seconds += elapsed
        if elapsed > 0, now.framesDecoded >= before.framesDecoded {
            framesPerSecond.append(Double(now.framesDecoded - before.framesDecoded) / elapsed)
        }
        framesDropped += max(now.framesDropped - before.framesDropped, 0)
        freezes += max(now.freezes - before.freezes, 0)
        let frames = now.framesDecoded - before.framesDecoded
        if frames > 0 {
            framesDecoded += frames
            decodeSeconds += max(now.decodeSeconds - before.decodeSeconds, 0)
        }
    }
}

private nonisolated extension CallPhase {
    var isReconnecting: Bool {
        if case .reconnecting = self {
            return true
        }
        return false
    }

    var isActive: Bool {
        if case .active = self {
            return true
        }
        return false
    }
}
