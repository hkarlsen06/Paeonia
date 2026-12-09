import Foundation

/// The log line about a sample, with the rates since an earlier one.
nonisolated extension CallStatsSample {
    /// One log line with the rates since `previous`. Each video stream that has sent or received has
    /// its own part.
    func line(since previous: CallStatsSample) -> String {
        let elapsed = max(seconds - previous.seconds, 0.001)
        var parts = [
            "audio \(show(audio.codec)) \(kbps(audio.bytesSent, previous.audio.bytesSent, elapsed)) kbps"
                + " \(tenths(Double(audio.packetsSent - previous.audio.packetsSent) / elapsed)) packets/s"
                + ", level \(whole(microphoneLevel(since: previous))) dBFS"
        ]
        for role in CallVideoRole.allCases where video[role].sent.bytesSent > 0 {
            parts.append(sentLine(of: role, since: previous, elapsed: elapsed))
        }
        for role in CallVideoRole.allCases where partnerVideo[role].bytesReceived > 0 {
            let received = partnerVideo[role].line(since: previous.partnerVideo[role], elapsed: elapsed)
            parts.append("partner \(role.logName) \(received)")
        }
        parts += [
            "encoder resets \(encoderTrouble.resets - previous.encoderTrouble.resets)"
                + " failed \(encoderTrouble.failedFrames - previous.encoderTrouble.failedFrames)"
                + " dropped \(encoderTrouble.droppedFrames - previous.encoderTrouble.droppedFrames)",
            "receive audio \(kbps(audioReceived.bytesReceived, previous.audioReceived.bytesReceived, elapsed)) kbps"
                + " video \(kbps(videoReceived.bytesReceived, previous.videoReceived.bytesReceived, elapsed)) kbps"
                + ", voice buffered \(whole(partnerAudio.bufferMilliseconds(since: previous.partnerAudio))) ms",
            "lost \(packetsLost - previous.packetsLost)",
            "rtt \(whole(roundTripSeconds.map { $0 * 1_000 })) ms",
            "available \(whole(availableOutgoingBitsPerSecond.map { $0 / 1_000 })) kbps",
            "path \(show(localCandidateType))/\(show(remoteCandidateType))",
        ]
        return parts.joined(separator: ", ")
    }

    private func sentLine(of role: CallVideoRole, since previous: CallStatsSample, elapsed: Double) -> String {
        let stream = video[role]
        let earlier = previous.video[role]
        return "\(role.logName) \(show(stream.sent.codec)) \(stream.line(since: earlier, elapsed: elapsed))"
            + ", resent \(kbps(stream.bytesResent, earlier.bytesResent, elapsed)) kbps"
            + " (\(stream.nacks - earlier.nacks) asked)"
            + ", jitter at partner \(whole(stream.partnerJitterSeconds.map { $0 * 1_000 })) ms"
            + (role == .screen ? screenCapturedLine(since: previous, elapsed: elapsed) : "")
    }

    private func screenCapturedLine(since previous: CallStatsSample, elapsed: Double) -> String {
        let captured = Double(screenCaptured.frames - previous.screenCaptured.frames) / elapsed
        return ", captured \(whole(captured)) fps \(show(screenCaptured.pixelFormat))"
    }
}

private nonisolated extension CallStatsSample.ReceivedAudio {
    /// How long the voice played since `earlier` waited in the jitter buffer, on average.
    func bufferMilliseconds(since earlier: Self) -> Double? {
        let played = samplesPlayed - earlier.samplesPlayed
        return played > 0 ? (bufferSeconds - earlier.bufferSeconds) / Double(played) * 1_000 : nil
    }
}

private nonisolated extension CallVideoRole {
    var logName: String {
        reportKey.replacing("_", with: " ")
    }
}

private nonisolated extension CallStatsSample.SentVideo {
    func line(since earlier: Self, elapsed: Double) -> String {
        let frame = frameWidth.flatMap { width in frameHeight.map { "\(width)x\($0)" } }
        let frames = framesEncoded - earlier.framesEncoded
        let encode = CallStatsSample.millisecondsPerFrame(
            seconds: encodeSeconds - earlier.encodeSeconds,
            frames: frames
        )
        let quantizer = frames > 0 ? Double(qpSum - earlier.qpSum) / Double(frames) : nil
        let encoder = show(encoderImplementation) + (isPowerEfficientEncoder == true ? " efficient" : "")
        return "\(kbps(sent.bytesSent, earlier.sent.bytesSent, elapsed)) kbps"
            + " (target \(whole(sent.targetBitsPerSecond.map { $0 / 1_000 })))"
            + " \(show(frame)) \(rate(sourceFrames(since: earlier), elapsed)) fps in"
            + " \(rate(framesEncoded(since: earlier), elapsed)) out"
            + " encode \(whole(encode)) ms qp \(whole(quantizer)) key \(keyFramesEncoded - earlier.keyFramesEncoded)"
            + " by \(encoder) limit \(show(qualityLimitation))"
    }
}

private nonisolated extension CallStatsSample.ReceivedVideo {
    func line(since earlier: Self, elapsed: Double) -> String {
        let decode = CallStatsSample.millisecondsPerFrame(
            seconds: decodeSeconds - earlier.decodeSeconds,
            frames: framesDecoded - earlier.framesDecoded
        )
        return "\(kbps(bytesReceived, earlier.bytesReceived, elapsed)) kbps"
            + " \(rate(framesDecoded - earlier.framesDecoded, elapsed)) fps"
            + " decode \(whole(decode)) ms"
            + ", dropped \(framesDropped - earlier.framesDropped) froze \(freezes - earlier.freezes)"
    }
}

private nonisolated func kbps(_ bytes: Int, _ earlier: Int, _ elapsed: Double) -> Int {
    Int((Double(bytes - earlier) * 8 / elapsed / 1_000).rounded())
}

private nonisolated func rate(_ frames: Int?, _ elapsed: Double) -> String {
    guard let frames, elapsed > 0 else { return "-" }
    return whole(Double(frames) / elapsed)
}

private nonisolated func show(_ value: (some Any)?) -> String {
    value.map { "\($0)" } ?? "-"
}

private nonisolated func tenths(_ value: Double) -> String {
    String(format: "%.1f", value)
}

private nonisolated func whole(_ value: Double?) -> String {
    show(value.map { Int($0.rounded()) })
}
