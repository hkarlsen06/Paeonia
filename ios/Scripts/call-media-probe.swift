// Runs a call between two WebRTC connections in one Mac process, with the app's real
// CallCodecs.swift, CallStatsLog.swift, CallVideoRole.swift and CallVoiceLevel.swift, and checks
// how the call compresses its media, with one camera and with both.
// Run it through scripts/call-media-probe, which finds the pinned LiveKitWebRTC build.
// `--defaults` skips CallCodecs to show WebRTC's own choices. The checks of CallCodecs
// choices then have to fail, which shows the probe tells the two apart (see `Check.Kind`).

import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import LiveKitWebRTC

@main
enum CallMediaProbe {
    /// How long the call runs, then the caller shares its screen beside its camera in each of
    /// `ScreenPhase.all`.
    static let callSeconds = 20.0
    static let screenSeconds = 10.0
    static let sampleInterval = Duration.milliseconds(100)

    static func main() async {
        let tuned = !CommandLine.arguments.contains("--defaults")
        say(tuned ? "Mode: CallCodecs" : "Mode: WebRTC defaults")
        LKRTCInitializeSSL()
        let microphone = FakeMicrophone()
        let encoders = CallVideoEncoderFactory()
        let factory = LKRTCPeerConnectionFactory(
            encoderFactory: tuned ? encoders : LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: LKRTCDefaultVideoDecoderFactory(),
            audioDevice: microphone
        )
        let caller = Peer(name: "caller", factory: factory, tuned: tuned)
        let partner = Peer(name: "partner", factory: factory, tuned: tuned)
        await connect(caller, partner, factory: tuned ? factory : nil)
        say("Connected. Sending a voice-like sound and silence by turns of 1 s, and panning 1080p noise at 30 fps, "
            + "for \(Int(callSeconds)) s.")

        let peers = [caller, partner]
        let (call, voice) = await run(peers, microphone)
        say("Sharing the caller's \(ScreenSource.width)x\(ScreenSource.height) screen of scrolling text with a video "
            + "playing on it, at about 48 fps at uneven gaps, beside its camera, for \(Int(screenSeconds)) s on a "
            + "cool phone's limits, then on a warm one's and on a hot one's.")
        let screenPhases = await shareScreen(caller, tuned: tuned, microphone)
        let limits = encoders.h265Encoders.allObjects.compactMap(\.appliedLimits)
        let afterVoice = await shareAfterVoice(factory: factory, tuned: tuned, microphone)
        let both = await bothCameras(factory: factory, tuned: tuned)
        let takeover = await bothAtOnce(factory: factory, tuned: tuned)

        let checks = descriptionChecks(caller, partner)
            + peers.flatMap { checks($0, call[$0.name] ?? []) }
            + voiceChecks(voice)
            + screenChecks(caller, shownBy: partner, screenPhases)
            + afterVoiceChecks(afterVoice)
            + bothCamerasChecks(both)
            + bothAtOnceChecks(takeover)
            + [encoderLimitsCheck(limits)]
        let passed = report(checks, tuned: tuned)
        caller.connection.close()
        partner.connection.close()
        exit(passed ? 0 : 1)
    }

    /// Runs the call and returns each peer's samples, and what the partner's voice ring showed.
    /// The ring reads every `CallVoiceMeter.interval`, as the call screen does, apart from the
    /// stats samples' `sampleInterval`.
    static func run(_ peers: [Peer], _ microphone: FakeMicrophone) async -> ([String: [Timed]], [VoiceReading]) {
        let statsLog = CallStatsLog { say("CallStatsLog caller: \($0)") }
        statsLog.start(peers[0].connection)
        defer { statsLog.stop() }
        let partner = peers[1]
        let reader = Task {
            var meter = CallVoiceMeter()
            var readings: [VoiceReading] = []
            while !Task.isCancelled {
                let sample = CallVoiceSample.read(partner.connection)
                let ring = meter.add(sample)
                readings.append(VoiceReading(microphoneSeconds: microphone.seconds, sample: sample, ring: ring))
                try? await Task.sleep(for: CallVoiceMeter.interval)
            }
            return readings
        }
        let samples = await record(peers, for: callSeconds, microphone) { _, _ in }
        reader.cancel()
        return (samples, await reader.value)
    }

    /// Samples each peer's stats every `sampleInterval` for `seconds`.
    static func record(
        _ peers: [Peer],
        for seconds: Double,
        _ microphone: FakeMicrophone,
        onSample: (Peer, CallStatsSample) -> Void
    ) async -> [String: [Timed]] {
        var samples: [String: [Timed]] = [:]
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(seconds) {
            for peer in peers {
                let sample = await CallStatsSample.read(peer.connection)
                onSample(peer, sample)
                samples[peer.name, default: []].append(Timed(microphone.seconds, sample))
            }
            try? await Task.sleep(for: sampleInterval)
        }
        return samples
    }

    /// Offers and answers the way `CallMediaSession` does, and applies `CallCodecs` at the same
    /// points when `factory` is set.
    static func connect(
        _ caller: Peer,
        _ partner: Peer,
        factory: LKRTCPeerConnectionFactory?,
        callerCamera: Bool = true
    ) async {
        let configure: (LKRTCRtpTransceiver) -> Void = { transceiver in
            factory.map { CallCodecs.configure(transceiver, factory: $0) }
        }
        let dtx: (LKRTCSessionDescription) -> LKRTCSessionDescription = { description in
            factory == nil ? description : CallCodecs.withOpusDTX(description)
        }
        let transceiverInit = LKRTCRtpTransceiverInit()
        transceiverInit.direction = .sendRecv
        if let audio = caller.connection.addTransceiver(with: caller.audioTrack, init: transceiverInit) {
            configure(audio)
        }
        addVideoSections(to: caller, init: transceiverInit, tuned: factory != nil, camera: callerCamera, configure)
        do {
            try await caller.connection.setLocalDescription(dtx(caller.connection.offer(for: noConstraints)))
            try await partner.connection.setRemoteDescription(caller.gatheredDescription())
            attachTracks(to: partner, configure)
            try await partner.connection.setLocalDescription(dtx(partner.connection.answer(for: noConstraints)))
            try await caller.connection.setRemoteDescription(partner.gatheredDescription())
        } catch {
            fail("offer and answer: \(error)")
        }
        caller.watchPartnerVideo()
        partner.watchPartnerVideo()
        let connected = await waitUntil(seconds: 10) {
            caller.connection.connectionState == .connected && partner.connection.connectionState == .connected
        }
        if !connected {
            fail("the two connections never connected")
        }
    }

    /// What the offer and the answer ask for.
    static func descriptionChecks(_ caller: Peer, _ partner: Peer) -> [Check] {
        let offer = caller.connection.localDescription?.sdp ?? ""
        let answer = partner.connection.localDescription?.sdp ?? ""
        say("Offer:\n" + mediaLines(offer))
        say("Answer:\n" + mediaLines(answer))
        return [
            Check("the offer asks for Opus DTX (usedtx=1)", .tuning, holds: opusAsksForDTX(offer)),
            Check("the answer asks for Opus DTX (usedtx=1)", .tuning, holds: opusAsksForDTX(answer)),
        ]
    }

    static func checks(_ peer: Peer, _ samples: [Timed]) -> [Check] {
        guard let last = samples.last?.sample else { fail("no stats from \(peer.name)") }
        let name = peer.name
        let audio = AudioTurns(samples)
        let first = last.video[.camera(.first)]
        let target = samples.compactMap(\.sample.video[.camera(.first)].sent.targetBitsPerSecond).max() ?? 0
        let peak = (two: peakVideoBitsPerSecond(samples, over: 2), ten: peakVideoBitsPerSecond(samples, over: 10))
        let widest = samples.compactMap(\.sample.video[.camera(.first)].frameWidth).max() ?? 0
        let shown = peer.partnerVideo.snapshot()
        say("\(name) audio: \(Int(audio.speech.packetsPerSecond)) packets/s and \(Int(audio.speech.bytesPerPacket)) "
            + "bytes a packet in speech, \(Int(audio.silence.packetsPerSecond)) packets/s in silence")
        let path = last.mediaPath.map { "\($0)" } ?? "unknown"
        say("\(name) video on the \(path) path: \(first.sent.codec ?? "-"), "
            + "highest encoder target \(Int(target / 1_000)) kbps, peak sent \(Int(peak.two / 1_000)) kbps over 2 s "
            + "and \(Int(peak.ten / 1_000)) kbps over 10 s, widest frame \(widest); it showed \(shown.frames) "
            + "partner frames, last \(shown.size)")
        return [
            sectionCheck(peer),
            Check("\(name) finds the direct path", .always, holds: last.mediaPath == .direct),
            Check(
                "\(name)'s audio packets in speech carry two Opus frames (RED): over 120 bytes, "
                    + "where one 32 kbps frame is 80",
                .tuning,
                holds: audio.speech.bytesPerPacket > 120
            ),
            Check(
                "\(name) sends under 30% as many audio packets in silence as in speech (DTX)",
                .tuning,
                holds: audio.silence.packetsPerSecond < 0.3 * audio.speech.packetsPerSecond
            ),
            Check("\(name) sends video as video/H265", .tuning, holds: first.sent.codec == "video/H265"),
            Check(
                "\(name)'s video encoder target on the direct path goes over WebRTC's own 2.5 Mbps",
                .tuning,
                holds: target > 2_500_000
            ),
            Check("\(name)'s video encoder target stays at or under 4 Mbps", .always, holds: target <= 4_000_000),
            Check("\(name)'s sent video stays under 4.4 Mbps over every 10 s", .always, holds: peak.ten < 4_400_000),
            Check("\(name)'s sent video reaches over 1 Mbps", .always, holds: peak.two > 1_000_000),
            Check("\(name) shows over 100 frames of the partner's video", .always, holds: shown.frames > 100),
        ]
    }

    /// What the partner's voice ring would show against what the fake microphone sent. Skips the
    /// first 0.4 s of each turn, as `AudioTurns` does, and the ring's half second fall can still
    /// show in the first part of a silent turn.
    static func voiceChecks(_ readings: [VoiceReading]) -> [Check] {
        let settled = readings.filter { $0.microphoneSeconds.truncatingRemainder(dividingBy: 1) > 0.4 }
        let speech = settled.filter { FakeMicrophone.isSpeech(at: $0.microphoneSeconds) }
        let silence = settled.filter { !FakeMicrophone.isSpeech(at: $0.microphoneSeconds) }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
        func decibels(_ group: [VoiceReading]) -> Double {
            mean(group.compactMap { $0.sample }.map { 20 * log10(max($0.level, 1e-5)) })
        }
        let speechRing = mean(speech.map(\.ring))
        let silenceRing = mean(silence.map(\.ring))
        say("partner voice: \(readings.count) reads, \(readings.compactMap(\.sample).count) with a level. In speech "
            + String(format: "%.1f dB raw, ring %.2f; in silence %.1f dB raw, ring %.2f", decibels(speech), speechRing,
                     decibels(silence), silenceRing))
        return [
            Check(
                "the partner's voice level shows in the audio it receives",
                .always,
                holds: readings.contains { ($0.sample?.level ?? 0) > 0 }
            ),
            Check(
                "the voice ring is over 0.6 on average in speech and under 0.15 in silence",
                .always,
                holds: speechRing > 0.6 && silenceRing < 0.15
            ),
        ]
    }

    /// Every H.265 encoder of the call caps one frame at `CallH265Encoder.framesInOne` frames'
    /// worth of bits, in a window of one frame's time, and a second at 1.5 seconds' worth.
    static func encoderLimitsCheck(_ limits: [[Double]?]) -> Check {
        let shown = limits.map { $0.map { $0.map { String(format: "%g", $0) }.joined(separator: "/") } ?? "-" }
        say("H.265 encoders' VideoToolbox data rate limits: " + shown.joined(separator: "; "))
        return Check(
            "the call's H.265 encoders cap a frame's size in VideoToolbox",
            .tuning,
            holds: !limits.isEmpty && limits.allSatisfy { $0?.count == 4 && ($0?[1] ?? 1) <= 0.1 }
        )
    }

    /// Prints each check and returns whether every one came out as this run expects.
    static func report(_ checks: [Check], tuned: Bool) -> Bool {
        var passed = true
        for check in checks {
            guard let wanted = check.expected(tuned: tuned) else {
                say("SKIP \(check.claim)")
                continue
            }
            passed = passed && check.holds == wanted
            say("\(check.holds == wanted ? "PASS" : "FAIL") \(wanted ? "" : "not: ")\(check.claim)")
        }
        return passed
    }

    static let noConstraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    static func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while !condition() {
            guard ContinuousClock.now - start < .seconds(seconds) else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    nonisolated static func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("call-media-probe: \(message)\n".utf8))
        exit(1)
    }
}

/// The call's video sections, by role.
extension CallMediaProbe {
    /// The caller's first offer: the camera's section sends, the screen's waits for a share, and the
    /// second camera's never sends.
    static func addVideoSections(
        to caller: Peer,
        init transceiverInit: LKRTCRtpTransceiverInit,
        tuned: Bool,
        camera: Bool,
        _ configure: (LKRTCRtpTransceiver) -> Void
    ) {
        guard let sections = CallVideoSections.add(to: caller.connection, init: transceiverInit) else {
            fail("could not add the caller's video sections")
        }
        for (role, transceiver) in sections.transceivers {
            configure(transceiver)
            switch role {
            case .camera(.first):
                transceiver.sender.track = camera ? caller.videoTrack : nil
            case .screen:
                if tuned {
                    CallCodecs.limitScreen(transceiver.sender, to: .screen())
                }
            case .camera(.second):
                break
            }
        }
    }

    /// The answering phone's tracks, on the transceivers the offer made.
    static func attachTracks(to partner: Peer, _ configure: (LKRTCRtpTransceiver) -> Void) {
        guard let sections = CallVideoSections(partner.connection.transceivers) else {
            fail("the partner's offer does not have the table's video sections")
        }
        for transceiver in partner.connection.transceivers {
            transceiver.setDirection(.sendRecv, error: nil)
            configure(transceiver)
        }
        partner.connection.transceivers.first { $0.mediaType == .audio }?.sender.track = partner.audioTrack
        sections.transceivers[.camera(.first)]?.sender.track = partner.videoTrack
    }

    /// The call's SDP and `CallVideoSections` agree on one audio section, then three video ones in
    /// the order of the table, whose roles are written out here so a changed table fails.
    static func sectionCheck(_ peer: Peer) -> Check {
        let lines = (peer.connection.localDescription?.sdp ?? "").components(separatedBy: "\r\n")
        let kinds = lines.filter { $0.hasPrefix("m=") }.map { String($0.dropFirst(2).prefix { $0 != " " }) }
        let mids = lines.filter { $0.hasPrefix("a=mid:") }.map { String($0.dropFirst(6)) }
        let roles = CallVideoSections(peer.connection.transceivers)?.roleByMid ?? [:]
        let videoRoles = mids.dropFirst().map { roles[$0] }
        let shown = videoRoles.map { $0.map(String.init(describing:)) ?? "-" }.joined(separator: ", ")
        say("\(peer.name) sections: \(kinds.joined(separator: ", ")), mids \(mids.joined(separator: ", ")), "
            + "video roles \(shown)")
        let expected: [CallVideoRole?] = [.camera(.first), .screen, .camera(.second)]
        return Check(
            "\(peer.name) has audio, then three video sections: first camera lane, screen, second camera lane",
            .always,
            holds: kinds == ["audio", "video", "video", "video"] && videoRoles == expected
        )
    }
}

/// The screen share: the caller shares a scrolling screen beside its camera.
extension CallMediaProbe {
    /// Turns the caller's screen share on the way `CallMediaSession` does, and records the caller
    /// in each phase.
    static func shareScreen(
        _ caller: Peer,
        tuned: Bool,
        _ microphone: FakeMicrophone
    ) async -> [(ScreenPhase, [Timed])] {
        caller.screenSender.track = caller.screenTrack
        caller.screen.start()
        let statsLog = CallStatsLog { say("CallStatsLog caller: \($0)") }
        statsLog.start(caller.connection)
        defer {
            statsLog.stop()
            caller.screen.stop()
        }
        var phases: [(ScreenPhase, [Timed])] = []
        for phase in ScreenPhase.all {
            if tuned {
                CallCodecs.limitVideo(
                    caller.videoSender,
                    to: CallVideoLimits(heat: phase.heat, shown: .small)
                )
                let screenLimits = CallVideoLimits.screen(heat: phase.heat)
                CallCodecs.limitScreen(caller.screenSender, to: screenLimits)
                caller.screen.setMaxFramesPerSecond(screenLimits.maxFramesPerSecond)
            }
            let samples = await record([caller], for: screenSeconds, microphone) { _, _ in }[caller.name] ?? []
            phases.append((phase, samples))
        }
        return phases
    }

    /// The caller's screen beside its camera, in each phase.
    static func screenChecks(_ caller: Peer, shownBy partner: Peer, _ phases: [(ScreenPhase, [Timed])]) -> [Check] {
        let shown = partner.partnerScreen.snapshot()
        say("partner showed \(shown.frames) frames of the caller's screen, last \(shown.size)")
        return phases.flatMap { screenChecks($0, $1) }
            + [Check("the partner shows over 100 frames of the caller's screen", .always, holds: shown.frames > 100)]
    }

    static func screenChecks(_ phase: ScreenPhase, _ samples: [Timed]) -> [Check] {
        let run = ScreenRun(samples)
        say("caller screen on \(phase.name): \(run.summary)")
        let caller = "the caller's screen on \(phase.name)"
        let camera = "the caller's camera beside its screen on \(phase.name)"
        let checks = [
            Check("\(caller) goes as video/H265", .tuning, holds: run.codec == "video/H265"),
            Check(
                "\(caller) sends about \(phase.framesPerSecond) fps: a median over 80% of it, and never 2 over",
                .tuning,
                holds: run.sends(about: phase.framesPerSecond)
            ),
            Check(
                "\(caller) fits its bits with a picture under \(phase.maxWidth) wide, not with fewer frames",
                .tuning,
                holds: (run.widths.min() ?? phase.maxWidth) < phase.maxWidth
            ),
            Check(
                "\(caller) has an encoder target at or under \(Int(phase.screenBudget / 1_000)) kbps",
                phase.screenBudgetKind,
                holds: run.screenTarget > 0 && run.screenTarget <= phase.screenBudget
            ),
            Check(
                "\(camera) stays at or under \(Int(phase.cameraBudget / 1_000)) kbps",
                .tuning,
                holds: run.cameraTarget > 0 && run.cameraTarget <= phase.cameraBudget
            ),
            Check("\(camera) sends at most \(phase.cameraMax) fps", .tuning, holds: run.cameraRate <= phase.cameraMax),
            Check(
                "the caller's screen and camera on \(phase.name) send under \(Int(phase.totalCap * 1.1 / 1_000)) kbps "
                    + "together over every 5 s",
                phase.totalCapKind,
                holds: run.peakTogether < phase.totalCap * 1.1
            ),
        ]
        guard phase.maxWidth < ScreenSource.width else { return checks }
        return checks + [Check(
            "\(caller) is never over \(phase.maxWidth) wide, the size the heat allows",
            .tuning,
            holds: !run.widths.isEmpty && run.widths.allSatisfy { $0 <= phase.maxWidth }
        )]
    }
}

/// A phone that has sent only its voice starts sharing its screen, as an iPad with its camera off
/// did on 2026-11-17 (`CallCodecs.startVideoEstimate`). The probe's peers probe their way higher
/// on the Mac's loopback, so the run sets the iPad's 300 kbps itself, which WebRTC lowers further
/// while only voice goes. It checks that the lift sets WebRTC's estimate, and that a share started
/// from it begins near full size, where one started from voice's estimate begins at a quarter of
/// the width.
extension CallMediaProbe {
    static let afterVoiceSeconds = 4.0
    /// About how long ScreenCaptureKit takes to start capturing after the person picks, which is
    /// the head start `CallMediaSession` gives the lift.
    static let captureStart = Duration.milliseconds(300)

    /// A new call whose caller keeps its camera off and shares its screen the way
    /// `CallMediaSession` starts one.
    static func shareAfterVoice(
        factory: LKRTCPeerConnectionFactory,
        tuned: Bool,
        _ microphone: FakeMicrophone
    ) async -> AfterVoice? {
        guard tuned else { return nil }
        say("Starting a new call whose caller sends only its voice, then shares its screen for "
            + "\(Int(afterVoiceSeconds)) s on a cool phone's limits.")
        let sharer = Peer(name: "sharer", factory: factory, tuned: true)
        let watcher = Peer(name: "watcher", factory: factory, tuned: true)
        defer {
            sharer.screen.stop()
            sharer.connection.close()
            watcher.connection.close()
        }
        await connect(sharer, watcher, factory: factory, callerCamera: false)
        let limits = CallVideoLimits.screen()
        CallCodecs.limitScreen(sharer.screenSender, to: limits)
        // WebRTC's own probing after the connection ends first, so it cannot lift the estimate.
        _ = await record([sharer], for: 3, microphone) { _, _ in }
        sharer.connection.setBweMinBitrateBps(nil, currentBitrateBps: NSNumber(value: 300_000), maxBitrateBps: nil)
        let voice = await record([sharer], for: 2, microphone) { _, _ in }[sharer.name] ?? []
        let available = voice.last?.sample.availableOutgoingBitsPerSecond
        CallCodecs.startVideoEstimate(sharer.connection, available: available, limits: limits)
        try? await Task.sleep(for: captureStart)
        let lifted = await CallStatsSample.read(sharer.connection).availableOutgoingBitsPerSecond
        sharer.screenSender.track = sharer.screenTrack
        sharer.screen.start()
        let share = await record([sharer], for: afterVoiceSeconds, microphone) { _, _ in }[sharer.name] ?? []
        return AfterVoice(voice: available, lifted: lifted, share: share)
    }

    static func afterVoiceChecks(_ run: AfterVoice?) -> [Check] {
        guard let run else { return [] }
        let widths = run.share.compactMap(\.sample.video[.screen].frameWidth)
        let sent = peakBitsPerSecond(run.share, over: 1) { $0.video[.screen].sent.bytesSent }
        let start = min(CallCodecs.videoStartBitsPerSecond, CallVideoLimits.screen().maxBitsPerSecond)
        say("screen after voice alone: estimate \(Int((run.voice ?? 0) / 1_000)) kbps after voice, "
            + "\(Int((run.lifted ?? 0) / 1_000)) kbps after the lift; the screen then sent up to "
            + "\(Int(sent / 1_000)) kbps over 1 s, frames \(widths.min() ?? 0) to \(widths.max() ?? 0) wide")
        return [
            Check(
                "a phone that sent only its voice estimates its upload under 400 kbps",
                .tunedRunOnly,
                holds: (run.voice ?? .infinity) < 400_000
            ),
            Check(
                "a share after voice alone lifts WebRTC's estimate to at least \(start / 1_000) kbps before it starts",
                .tunedRunOnly,
                holds: (run.lifted ?? 0) >= Double(start)
            ),
            Check(
                "that share sends over 1 Mbps over a second and is never under 3/4 of its width",
                .tunedRunOnly,
                holds: sent > 1_000_000 && !widths.isEmpty
                    && widths.allSatisfy { $0 >= ScreenSource.width * 3 / 4 - 4 }
            ),
        ]
    }
}

/// Both cameras, as `CallCameraMedia` runs them: the caller's first camera lane sends alone, then
/// its second lane starts beside it and stops again. Each lane sends its own noise, the second
/// brighter, so the partner can tell which arrived on which lane.
extension CallMediaProbe {
    static let aloneSeconds = 3.0
    static let bothSeconds = 8.0
    /// How long the second lane sends the strip the partner's screen asks for after it turns.
    static let reshapedSeconds = 6.0
    /// The strip the partner's screen asks for, which a tall phone's screen is about 1.22 and a tablet's
    /// is not, so a second lane that sent 4:3 whatever it was asked fails.
    static let requestedStrip: CGFloat = 1.6
    /// The strip it asks for once it is turned on its side, which a phone's screen gives about 0.82.
    static let turnedStrip: CGFloat = 0.82
    /// The first lane's longest wait between two frames at the partner while the second starts and
    /// stops. Under the 444 ms a capturer's start froze the other camera in the spike on 2026-11-30,
    /// so a second lane that stalled the first that way fails.
    static let longestGap = 0.3

    static func bothCameras(factory: LKRTCPeerConnectionFactory, tuned: Bool) async -> BothCameras {
        say("Starting a new call whose caller sends its first camera alone for \(Int(aloneSeconds)) s, then both "
            + "cameras, the first the camera's own 4:3 and the second the \(requestedStrip) strip asked for, for "
            + "\(Int(bothSeconds)) s, then the second the \(turnedStrip) strip the turned screen asks for for "
            + "\(Int(reshapedSeconds)) s, then the first alone again for "
            + "\(Int(aloneSeconds)) s.")
        let caller = Peer(name: "both-caller", factory: factory, tuned: tuned)
        let partner = Peer(name: "both-partner", factory: factory, tuned: tuned)
        let source = factory.videoSource()
        let secondCamera = NoiseCamera(source: source, brightness: 112)
        let secondTrack = factory.videoTrack(with: source, trackId: "camera-second")
        defer {
            secondCamera.stop()
            caller.connection.close()
            partner.connection.close()
        }
        await connect(caller, partner, factory: tuned ? factory : nil)
        let senders: CallByLane<LKRTCRtpSender> = CallByLane { caller.sender(of: .camera($0)) }
        let alone = CallVideoLimits(heat: .normal, shown: .large)
        limitCameras(senders, to: alone, tuned: tuned)
        _ = await recordLanes(caller, for: aloneSeconds)

        partner.partnerVideo.watchGaps()
        let started = ProcessInfo.processInfo.systemUptime
        senders.second.track = secondTrack
        limitCameras(senders, to: .eachOfBothCameras, tuned: tuned)
        caller.camera.setCrop(.main)
        secondCamera.setCrop(.strip(Self.requestedStrip))
        secondCamera.start()
        let both = await recordLanes(caller, for: bothSeconds)
        secondCamera.setCrop(.strip(Self.turnedStrip))
        let reshaped = await recordLanes(caller, for: reshapedSeconds)

        let stopped = ProcessInfo.processInfo.systemUptime
        senders.second.track = nil
        caller.camera.setCrop(nil)
        limitCameras(senders, to: alone, tuned: tuned)
        _ = await recordLanes(caller, for: aloneSeconds)
        let gap = partner.partnerVideo.longestGapWatched()
        return BothCameras(
            sent: both,
            reshaped: reshaped,
            shown: CallByLane(first: partner.partnerVideo, second: partner.partnerSecondCamera),
            firstLaneGap: gap.seconds,
            firstLaneGapEnd: gap.end < stopped ? (gap.end - started, "started") : (gap.end - stopped, "stopped")
        )
    }

    static func say(_ run: BothCameras, _ lanes: CallByLane<LaneRun>) {
        for lane in CallCameraLane.allCases {
            let shown = run.shown[lane].snapshot()
            let luma = run.shown[lane].meanLuma().map { String(format: "%.0f", $0) } ?? "-"
            say("both cameras, \(lane) lane: \(lanes[lane].summary); the partner showed \(shown.frames) frames, "
                + "last \(shown.size), brightness \(luma)")
        }
        let (after, event) = run.firstLaneGapEnd
        say("both cameras: the first lane's longest gap at the partner was \(Int(run.firstLaneGap * 1_000)) ms, "
            + String(format: "ending %.2f s after the second lane %@", after, event))
    }

    /// Limits both camera lanes the way `CallCameraMedia.apply` does.
    static func limitCameras(_ senders: CallByLane<LKRTCRtpSender>, to limits: CallVideoLimits, tuned: Bool) {
        guard tuned else { return }
        for lane in CallCameraLane.allCases {
            CallCodecs.limitVideo(senders[lane], to: limits)
        }
    }

    static func recordLanes(_ peer: Peer, for seconds: Double) async -> [CallStatsSample] {
        var samples: [CallStatsSample] = []
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(seconds) {
            samples.append(await CallStatsSample.read(peer.connection))
            try? await Task.sleep(for: sampleInterval)
        }
        return samples
    }

    static func bothCamerasChecks(_ run: BothCameras) -> [Check] {
        let lanes: CallByLane<LaneRun> = CallByLane { LaneRun(run.sent, $0) }
        say(run, lanes)
        let shows = { (counter: FrameCounter, isBright: Bool) in
            counter.snapshot().frames > 100 && counter.meanLuma().map { ($0 >= 124) == isBright } == true
        }
        let both = [lanes.first, lanes.second]
        let cap = Double(CallVideoLimits.eachOfBothCameras.maxBitsPerSecond)
        return [
            Check(
                "both camera lanes arrive at the partner on their own roles: over 100 frames each, the first lane's "
                    + "dark noise on the first and the second lane's bright noise on the second",
                .always,
                holds: shows(run.shown.first, false) && shows(run.shown.second, true)
            ),
            Check(
                "while both send, the main lane sends 4:3 and the other the \(Self.requestedStrip) strip asked for",
                .always,
                holds: lanes.first.sends(.main) && lanes.second.sends(.strip(Self.requestedStrip))
            ),
            Check(
                "when the partner's screen asks for the \(Self.turnedStrip) strip, the other lane follows it",
                .always,
                holds: LaneRun(run.reshaped, .second).sends(.strip(Self.turnedStrip))
            ),
            Check(
                "each camera lane sends over 20 fps while both send",
                .always,
                holds: both.allSatisfy { $0.typicalRate > 20 }
            ),
            Check(
                "each camera lane's encoder target stays at or under \(Int(cap / 1_000)) kbps while both send",
                .tuning,
                holds: both.allSatisfy { $0.target > 0 && $0.target <= cap }
            ),
            Check(
                "the first lane's pictures keep coming while the second starts and stops: no gap over "
                    + "\(Int(longestGap * 1_000)) ms at the partner",
                .always,
                holds: run.firstLaneGap > 0 && run.firstLaneGap <= longestGap
            ),
        ]
    }
}

/// Both phones start both camera lanes at the same moment, which only one may keep (`CallTurns`). Each
/// phone's turn crosses a link that takes `oneWay` each way, and the phone that hears a higher turn, or an
/// equal one while it is not the caller, stops its second lane, as `CallMediaSession` does.
extension CallMediaProbe {
    static let oneWay = Duration.milliseconds(40)
    static let settleSeconds = 1.5
    static let afterSeconds = 2.0
    /// What one round trip takes on that link, and what the check allows for the encoders and the
    /// timers on top of it.
    static let roundTripSeconds = 0.08
    static let settleMargin = 0.15

    final class TakeoverPhone {
        let peer: Peer
        let isCaller: Bool
        let second: NoiseCamera
        let track: LKRTCVideoTrack
        var turns = CallTurns()
        var stoppedBothAt: Double?
        weak var other: TakeoverPhone?
        var startedAt = ProcessInfo.processInfo.systemUptime

        init(_ peer: Peer, isCaller: Bool, factory: LKRTCPeerConnectionFactory, brightness: UInt8) {
            self.peer = peer
            self.isCaller = isCaller
            let source = factory.videoSource()
            second = NoiseCamera(source: source, brightness: brightness)
            track = factory.videoTrack(with: source, trackId: "camera-second")
        }

        var secondSender: LKRTCRtpSender { peer.sender(of: .camera(.second)) }

        func startBoth(tuned: Bool) {
            startedAt = ProcessInfo.processInfo.systemUptime
            secondSender.track = track
            CallMediaProbe.limitCameras(
                CallByLane { peer.sender(of: .camera($0)) }, to: .eachOfBothCameras, tuned: tuned)
            second.start()
            _ = turns.ownRuns(true)
            tell()
        }

        private func tell() {
            let turn = turns.own
            Task {
                try? await Task.sleep(for: CallMediaProbe.oneWay)
                other?.hear(turn)
            }
        }

        private func hear(_ turn: Int?) {
            turns.partnerChanged(to: turn)
            guard turns.ownGivesWay(isCaller: isCaller), turns.own != nil else { return }
            secondSender.track = nil
            second.stop()
            _ = turns.ownRuns(false)
            stoppedBothAt = ProcessInfo.processInfo.systemUptime - startedAt
            tell()
        }
    }

    static func bothAtOnce(factory: LKRTCPeerConnectionFactory, tuned: Bool) async -> BothAtOnce {
        say("Starting a new call whose two phones start both camera lanes at the same moment, over a link of "
            + "\(Int(roundTripSeconds * 500)) ms each way.")
        let callerPeer = Peer(name: "once-caller", factory: factory, tuned: tuned)
        let calledPeer = Peer(name: "once-called", factory: factory, tuned: tuned)
        let caller = TakeoverPhone(callerPeer, isCaller: true, factory: factory, brightness: 112)
        let called = TakeoverPhone(calledPeer, isCaller: false, factory: factory, brightness: 112)
        caller.other = called
        called.other = caller
        defer {
            caller.second.stop()
            called.second.stop()
            callerPeer.connection.close()
            calledPeer.connection.close()
        }
        await connect(callerPeer, calledPeer, factory: tuned ? factory : nil)
        calledPeer.sender(of: .camera(.first)).track = calledPeer.videoTrack
        caller.startBoth(tuned: tuned)
        called.startBoth(tuned: tuned)
        try? await Task.sleep(for: .seconds(settleSeconds))
        let before = [await CallStatsSample.read(callerPeer.connection), await CallStatsSample.read(calledPeer.connection)]
        try? await Task.sleep(for: .seconds(afterSeconds))
        let after = [await CallStatsSample.read(callerPeer.connection), await CallStatsSample.read(calledPeer.connection)]
        func sent(_ phone: Int, _ lane: CallCameraLane) -> Int {
            after[phone].video[.camera(lane)].sent.bytesSent - before[phone].video[.camera(lane)].sent.bytesSent
        }
        return BothAtOnce(
            secondLaneBytes: [sent(0, .second), sent(1, .second)],
            firstLaneBytes: [sent(0, .first), sent(1, .first)],
            stoppedAfter: [caller.stoppedBothAt, called.stoppedBothAt])
    }

    static func bothAtOnceChecks(_ run: BothAtOnce) -> [Check] {
        let stopped = run.stoppedAfter.map { $0.map { String(format: "%.0f ms", $0 * 1_000) } ?? "-" }
        say("both at once: second lane bytes in the last \(Int(afterSeconds)) s caller \(run.secondLaneBytes[0]), "
            + "called \(run.secondLaneBytes[1]); first lane caller \(run.firstLaneBytes[0]), called "
            + "\(run.firstLaneBytes[1]); second lane stopped after caller \(stopped[0]), called \(stopped[1])")
        let settled = run.stoppedAfter[1].map { $0 <= roundTripSeconds + settleMargin } ?? false
        return [
            Check(
                "both phones start both lanes at once and settle to one sender within a round trip: the caller "
                    + "keeps both, the called phone's second lane stops, and the caller's never does",
                .always,
                holds: run.secondLaneBytes[0] > 50_000 && run.secondLaneBytes[1] == 0 && settled
                    && run.stoppedAfter[0] == nil
            ),
            Check(
                "neither phone cancels: both first lanes keep sending after the settle",
                .always,
                holds: run.firstLaneBytes.allSatisfy { $0 > 50_000 }
            ),
        ]
    }
}

struct BothAtOnce {
    /// Each phone's bytes sent on its second lane, then its first, after the settle: the caller's, the called phone's.
    let secondLaneBytes: [Int]
    let firstLaneBytes: [Int]
    /// How long after the start each phone stopped its second lane, or nil when it did not.
    let stoppedAfter: [Double?]
}

struct BothCameras {
    /// The caller's stats while both lanes sent.
    let sent: [CallStatsSample]
    /// The caller's stats once the other lane's strip changed.
    let reshaped: [CallStatsSample]
    let shown: CallByLane<FrameCounter>
    let firstLaneGap: Double
    /// How long after the second lane started or stopped the first lane's longest gap ended.
    let firstLaneGapEnd: (seconds: Double, after: String)
}

/// One lane's sending while both cameras sent, from 2 s in, once the encoders follow the limits.
struct LaneRun {
    let typicalRate: Double
    let target: Double
    let peak: Double
    let sizes: Set<String>
    /// Width over height of every frame sent.
    let shapes: [Double]
    let limitations: Set<String>

    init(_ samples: [CallStatsSample], _ lane: CallCameraLane) {
        let start = samples.first?.seconds ?? 0
        let settled = samples.filter { $0.seconds - start >= 2 }
        let sent = settled.map { $0.video[.camera(lane)] }

        let rates = sent.compactMap(\.framesPerSecond).sorted()
        typicalRate = rates.isEmpty ? 0 : rates[rates.count / 2]
        target = sent.compactMap(\.sent.targetBitsPerSecond).max() ?? 0
        var peak = 0.0
        for (index, earlier) in settled.enumerated() {
            guard let later = settled[index...].first(where: { $0.seconds - earlier.seconds >= 2 }) else { break }
            let bytes = later.video[.camera(lane)].sent.bytesSent - earlier.video[.camera(lane)].sent.bytesSent
            peak = max(peak, Double(bytes) * 8 / (later.seconds - earlier.seconds))
        }
        self.peak = peak
        let shapes = sent.compactMap { stream in
            stream.frameWidth.flatMap { width in stream.frameHeight.map { (width, $0) } }
        }
        sizes = Set(shapes.map { "\($0)x\($1)" })
        self.shapes = shapes.map { Double($0) / Double($1) }
        limitations = Set(sent.compactMap(\.qualityLimitation))
    }

    /// Every frame sent has `crop`'s shape, give or take the encoder's rounding to even pixels. The probe's
    /// frames are not turned, as a phone held on its side sends them.
    func sends(_ crop: CallCameraCrop) -> Bool {
        !shapes.isEmpty && shapes.allSatisfy { abs($0 - crop.aspectRatio(sideways: true)) < 0.02 }
    }

    var summary: String {
        "\(Int(typicalRate)) fps typical, highest encoder target \(Int(target / 1_000)) kbps, peak sent "
            + "\(Int(peak / 1_000)) kbps over 2 s, frames \(sizes.sorted().joined(separator: ", ")), limited by "
            + (limitations.isEmpty ? "-" : limitations.sorted().joined(separator: ", "))
    }
}

struct AfterVoice {
    let voice: Double?
    let lifted: Double?
    let share: [Timed]
}

/// What the caller's screen and the camera beside it sent in one phase, from 2 s in, once the
/// encoders follow the phase's limits.
struct ScreenRun {
    let codec: String?
    let screenTarget: Double
    let cameraTarget: Double
    let widths: [Int]
    /// The median of the screen's frame rate samples.
    let typicalRate: Double
    let fastestRate: Double
    let cameraRate: Double
    let peakTogether: Double
    let limitations: [String]

    init(_ samples: [Timed]) {
        let settled = samples.filter { $0.sample.seconds - (samples.first?.sample.seconds ?? 0) >= 2 }
        let screens = settled.map { $0.sample.video[.screen] }
        let cameras = settled.map { $0.sample.video[.camera(.first)] }
        let rates = screens.compactMap(\.framesPerSecond).sorted()
        codec = screens.last?.sent.codec
        screenTarget = screens.compactMap(\.sent.targetBitsPerSecond).max() ?? 0
        cameraTarget = cameras.compactMap(\.sent.targetBitsPerSecond).max() ?? 0
        widths = screens.compactMap(\.frameWidth)
        typicalRate = rates.isEmpty ? 0 : rates[rates.count / 2]
        fastestRate = rates.last ?? 0
        cameraRate = cameras.compactMap(\.framesPerSecond).max() ?? 0
        peakTogether = peakBitsPerSecond(settled, over: 5) {
            $0.video[.camera(.first)].sent.bytesSent + $0.video[.screen].sent.bytesSent
        }
        limitations = Set(screens.compactMap(\.qualityLimitation)).sorted()
    }

    func sends(about rate: Int) -> Bool {
        typicalRate > 0.8 * Double(rate) && fastestRate <= Double(rate + 1)
    }

    var summary: String {
        "\(codec ?? "-"), highest encoder target \(Int(screenTarget / 1_000)) kbps, frames \(widths.min() ?? 0) to "
            + "\(widths.max() ?? 0) wide, \(Int(typicalRate)) fps typical and \(Int(fastestRate)) at most, limited by "
            + "\(limitations.isEmpty ? "-" : limitations.joined(separator: ", ")); camera beside it: highest encoder "
            + "target \(Int(cameraTarget / 1_000)) kbps, up to \(Int(cameraRate)) fps; both together peak at "
            + "\(Int(peakTogether / 1_000)) kbps over 5 s"
    }
}

/// One stretch of the screen share: the limits it runs on, and what the checks expect of it.
struct ScreenPhase {
    let name: String
    let heat: CallHeat
    let screenBudget: Double
    let screenBudgetKind: Check.Kind
    /// The screen's limit in `CallVideoLimits`.
    let framesPerSecond: Int
    /// The widest the screen may be at this heat.
    let maxWidth: Int
    let cameraBudget: Double
    /// What the screen and the camera beside it may send together.
    let totalCap: Double
    let totalCapKind: Check.Kind

    /// One frame a second over the camera's limit beside the screen, for the stats' rounding.
    var cameraMax: Double {
        Double(CallVideoLimits(heat: heat, shown: .small).maxFramesPerSecond + 1)
    }

    static let all = [
        // WebRTC's own limit for a screen this size is 2.5 Mbps, under the cool phone's 4 Mbps.
        ScreenPhase(
            name: "a cool phone", heat: .normal,
            screenBudget: 4_000_000, screenBudgetKind: .always, framesPerSecond: 30, maxWidth: ScreenSource.width,
            cameraBudget: 1_500_000, totalCap: 5_500_000, totalCapKind: .tunedRunOnly
        ),
        // The screen stays whole at 30 fps, and the camera beside it gives way.
        ScreenPhase(
            name: "a warm phone", heat: .warm,
            screenBudget: 2_500_000, screenBudgetKind: .always, framesPerSecond: 30, maxWidth: ScreenSource.width,
            cameraBudget: 400_000, totalCap: 2_900_000, totalCapKind: .tuning
        ),
        ScreenPhase(
            name: "a hot phone", heat: .hot,
            screenBudget: 1_000_000, screenBudgetKind: .tuning, framesPerSecond: 24,
            maxWidth: Int((Double(ScreenSource.width) * 2 / 3).rounded()),
            cameraBudget: 150_000, totalCap: 1_150_000, totalCapKind: .tuning
        ),
    ]
}

struct Check {
    enum Kind {
        /// Holds with and without CallCodecs.
        case always
        /// Holds with CallCodecs and fails without it.
        case tuning
        /// Checked only with CallCodecs. Without it WebRTC lowers its own limit with the
        /// resolution it picks, so the result depends on the run.
        case tunedRunOnly
    }

    let claim: String
    let kind: Kind
    let holds: Bool

    init(_ claim: String, _ kind: Kind, holds: Bool) {
        self.claim = claim
        self.kind = kind
        self.holds = holds
    }

    /// Whether the check should hold in this run, or nil when the run does not check it.
    func expected(tuned: Bool) -> Bool? {
        switch kind {
        case .always: true
        case .tuning: tuned
        case .tunedRunOnly: tuned ? true : nil
        }
    }
}

/// A stats sample and where the fake microphone was in its sound at that moment.
struct Timed {
    let microphoneSeconds: Double
    let sample: CallStatsSample

    init(_ microphoneSeconds: Double, _ sample: CallStatsSample) {
        self.microphoneSeconds = microphoneSeconds
        self.sample = sample
    }
}

/// One read of the partner's voice, with where the fake microphone was and what the ring showed.
struct VoiceReading {
    let microphoneSeconds: Double
    let sample: CallVoiceSample?
    let ring: Double
}

/// What the audio sent in the speech turns and in the silent turns. Skips the first 0.4 s of
/// each turn, where Opus is still settling into the new sound.
struct AudioTurns {
    struct Totals {
        var packets = 0
        var bytes = 0
        var seconds = 0.0

        var packetsPerSecond: Double { Double(packets) / max(seconds, 0.001) }
        var bytesPerPacket: Double { Double(bytes) / Double(max(packets, 1)) }
    }

    var speech = Totals()
    var silence = Totals()

    init(_ samples: [Timed]) {
        for (earlier, later) in zip(samples, samples.dropFirst()) {
            let middle = (earlier.microphoneSeconds + later.microphoneSeconds) / 2
            guard middle.truncatingRemainder(dividingBy: 1) > 0.4 else { continue }
            let packets = later.sample.audio.packetsSent - earlier.sample.audio.packetsSent
            let bytes = later.sample.audio.bytesSent - earlier.sample.audio.bytesSent
            let seconds = later.sample.seconds - earlier.sample.seconds
            if FakeMicrophone.isSpeech(at: middle) {
                speech.packets += packets
                speech.bytes += bytes
                speech.seconds += seconds
            } else {
                silence.packets += packets
                silence.bytes += bytes
                silence.seconds += seconds
            }
        }
    }
}

func peakVideoBitsPerSecond(_ samples: [Timed], over window: Double) -> Double {
    peakBitsPerSecond(samples, over: window) { $0.video[.camera(.first)].sent.bytesSent }
}

func peakBitsPerSecond(_ samples: [Timed], over window: Double, bytes: (CallStatsSample) -> Int) -> Double {
    var peak = 0.0
    for (index, earlier) in samples.enumerated() {
        let windowEnd = samples[index...].first { $0.sample.seconds - earlier.sample.seconds >= window }
        guard let later = windowEnd else { break }
        let bits = Double(bytes(later.sample) - bytes(earlier.sample)) * 8
        peak = max(peak, bits / (later.sample.seconds - earlier.sample.seconds))
    }
    return peak
}

func opusAsksForDTX(_ sdp: String) -> Bool {
    let lines = sdp.components(separatedBy: "\r\n")
    let opus = lines.filter { $0.lowercased().contains(" opus/48000") }
        .compactMap { $0.split(separator: " ").first?.split(separator: ":").last }
    return !opus.isEmpty && opus.allSatisfy { payloadType in
        lines.contains { $0.hasPrefix("a=fmtp:\(payloadType) ") && $0.contains("usedtx=1") }
    }
}

/// Each media line with its two most preferred codecs, and the Opus settings.
func mediaLines(_ sdp: String) -> String {
    let lines = sdp.components(separatedBy: "\r\n")
    var shown: [String] = []
    for line in lines where line.hasPrefix("m=") {
        shown.append(line)
        for payloadType in line.split(separator: " ").dropFirst(3).prefix(2) {
            shown += lines.filter { $0.hasPrefix("a=rtpmap:\(payloadType) ") }
        }
    }
    shown += lines.filter { $0.hasPrefix("a=fmtp:") && $0.contains("useinbandfec") }
    return shown.map { "  " + $0 }.joined(separator: "\n")
}

/// One end of the call, with its own tracks fed by the shared fake microphone and its own
/// noise camera.
final class Peer {
    let name: String
    let connection: LKRTCPeerConnection
    let audioTrack: LKRTCAudioTrack
    let videoTrack: LKRTCVideoTrack
    let screenTrack: LKRTCVideoTrack
    let screen: ScreenSource
    let partnerVideo = FrameCounter()
    let partnerSecondCamera = FrameCounter()
    let partnerScreen = FrameCounter()
    let camera: NoiseCamera
    private var partnerTracks: [LKRTCVideoTrack] = []

    init(name: String, factory: LKRTCPeerConnectionFactory, tuned: Bool) {
        self.name = name
        let configuration = LKRTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        guard let connection = factory.peerConnection(
            with: configuration,
            constraints: CallMediaProbe.noConstraints,
            delegate: nil
        ) else {
            CallMediaProbe.fail("could not create the \(name) connection")
        }
        self.connection = connection
        let audioSource = factory.audioSource(with: CallMediaProbe.noConstraints)
        audioTrack = factory.audioTrack(with: audioSource, trackId: "audio")
        let source = factory.videoSource()
        videoTrack = factory.videoTrack(with: source, trackId: "video")
        camera = NoiseCamera(source: source)
        camera.start()
        let screenSource = tuned ? CallCodecs.screenSource(from: factory) : factory.videoSource(forScreenCast: true)
        screenTrack = factory.videoTrack(with: screenSource, trackId: "screen")
        screen = ScreenSource(source: screenSource)
    }

    /// The session description once every network candidate is in it, so the other end needs
    /// no candidates sent on their own.
    func gatheredDescription() async -> LKRTCSessionDescription {
        guard await CallMediaProbe.waitUntil(seconds: 10, { connection.iceGatheringState == .complete }),
              let description = connection.localDescription
        else {
            CallMediaProbe.fail("\(name) never finished gathering network candidates")
        }
        return description
    }

    var videoSender: LKRTCRtpSender {
        sender(of: .camera(.first))
    }

    var screenSender: LKRTCRtpSender {
        sender(of: .screen)
    }

    func sender(of role: CallVideoRole) -> LKRTCRtpSender {
        guard let transceiver = CallVideoSections(connection.transceivers)?.transceivers[role] else {
            CallMediaProbe.fail("\(name) has no \(role) video section")
        }
        return transceiver.sender
    }

    /// Keeps the tracks, because a track removes its renderers when it is freed.
    func watchPartnerVideo() {
        guard let sections = CallVideoSections(connection.transceivers),
              let camera = sections.transceivers[.camera(.first)]?.receiver.track as? LKRTCVideoTrack,
              let secondCamera = sections.transceivers[.camera(.second)]?.receiver.track as? LKRTCVideoTrack,
              let screen = sections.transceivers[.screen]?.receiver.track as? LKRTCVideoTrack
        else { CallMediaProbe.fail("\(name) does not receive the table's videos") }
        partnerTracks = [camera, secondCamera, screen]
        camera.add(partnerVideo)
        secondCamera.add(partnerSecondCamera)
        screen.add(partnerScreen)
    }
}

nonisolated final class FrameCounter: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var size = "-"
    private var lastArrival: Double?
    /// Nil until `watchGaps()`.
    private var longestGap: Double?
    private var longestGapEnd = 0.0
    private var lumaTotal = 0.0
    private var lumaReads = 0

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let luma = lock.withLock { frames % 15 == 0 } ? Self.middleLuma(of: frame) : nil
        lock.withLock {
            frames += 1
            size = "\(frame.width)x\(frame.height)"
            if let lastArrival, let longestGap, now - lastArrival > longestGap {
                self.longestGap = now - lastArrival
                longestGapEnd = now
            }
            lastArrival = now
            if let luma {
                lumaTotal += luma
                lumaReads += 1
            }
        }
    }

    func snapshot() -> (frames: Int, size: String) {
        lock.withLock { (frames, size) }
    }

    func watchGaps() {
        lock.withLock { longestGap = 0 }
    }

    /// The longest wait between two frames since `watchGaps()`, in seconds, and the system uptime
    /// at its end.
    func longestGapWatched() -> (seconds: Double, end: Double) {
        lock.withLock { (longestGap ?? 0, longestGapEnd) }
    }

    /// How bright the middle of every 15th frame is on average, from 0 to 255, or nil before a frame.
    func meanLuma() -> Double? {
        lock.withLock { lumaReads == 0 ? nil : lumaTotal / Double(lumaReads) }
    }

    private static func middleLuma(of frame: LKRTCVideoFrame) -> Double {
        let picture = frame.buffer.toI420()
        let side = min(64, Int(picture.width), Int(picture.height))
        let left = (Int(picture.width) - side) / 2
        let top = (Int(picture.height) - side) / 2
        var total = 0
        for row in top..<(top + side) {
            let line = picture.dataY + row * Int(picture.strideY) + left
            for column in 0..<side {
                total += Int(line[column])
            }
        }
        return Double(total) / Double(max(side * side, 1))
    }
}

/// 1920x1080 frames at 30 fps, as `CallCameras` captures, of a noise picture that pans, with fresh
/// grain on top, so the encoder always wants more bits than the cap allows. While both cameras send,
/// each sends its crop's centered window (`CallCameraCrop`), upright, as a phone on its side would.
nonisolated final class NoiseCamera: @unchecked Sendable {
    static let width = 1_920
    static let height = 1_080

    private let source: LKRTCVideoSource
    private let capturer: LKRTCVideoCapturer
    private let queue = DispatchQueue(label: "noise-camera")
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var random = Random(state: 0x9e37_79b9_7f4a_7c15)
    /// Twice the frame in each direction, so a frame-sized window can pan across it.
    private let picture: [UInt8]
    private var frameNumber = 0
    /// Added to every pixel, so the partner can tell two cameras apart.
    private let brightness: UInt8
    /// Only touched on `queue`.
    private var crop: CallCameraCrop?

    init(source: LKRTCVideoSource, brightness: UInt8 = 0) {
        self.source = source
        self.brightness = brightness
        capturer = LKRTCVideoCapturer(delegate: source)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: Self.width,
            kCVPixelBufferHeightKey: Self.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        let block = 8
        picture = (0..<(4 * Self.width * Self.height)).map { index in
            let row = index / (2 * Self.width) / block
            let column = index % (2 * Self.width) / block
            var cell = Random(state: UInt64(row &* 92_821 &+ column &* 68_917 &+ 1))
            return UInt8(truncatingIfNeeded: cell.next())
        }
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 30))
        timer.setEventHandler { [weak self] in self?.sendFrame() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
    }

    func setCrop(_ crop: CallCameraCrop?) {
        queue.async { self.crop = crop }
    }

    private func sendFrame() {
        guard let pool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        frameNumber += 1
        let left = frameNumber * 3 % Self.width
        let top = frameNumber % Self.height
        CVPixelBufferLockBaseAddress(buffer, [])
        if let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self),
           let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for row in 0..<Self.height {
                let from = (top + row) * 2 * Self.width + left
                for column in 0..<Self.width {
                    let grain = UInt8(truncatingIfNeeded: random.next()) % 9
                    luma[row * lumaRow + column] = brightness &+ picture[from + column] / 2 &+ grain
                }
            }
            let chromaBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1)
            memset(chroma, 128, chromaBytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let pixels = LKRTCCVPixelBuffer(pixelBuffer: buffer)
        let frame = LKRTCVideoFrame(
            buffer: crop.map { $0.crop(pixels, rotation: ._0) } ?? pixels,
            rotation: ._0,
            timeStampNs: Int64(CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1_000_000_000)
        )
        source.capturer(capturer, didCapture: frame)
    }
}

/// A phone screen at the size `CallScreenCapture` asks ScreenCaptureKit for, of lines of text-like
/// marks that scroll, with a video playing in a 16:9 box across the middle. Its frames come on a
/// 120 Hz display's ticks, about 48 a second at uneven gaps, as an iPhone's ScreenCaptureKit sent
/// them on 2026-11-17, and go to WebRTC through the app's `CallFrameGate`. The video is grain that
/// changes every frame, so the encoder wants more bits than the limits allow, as a phone screen
/// with a video or a game on it does.
nonisolated final class ScreenSource: @unchecked Sendable {
    static let width = 652
    static let height = 1_412
    static let videoRows = height / 3 ..< height / 3 + width * 9 / 16

    private let gate: CallFrameGate
    private var queue: DispatchQueue { gate.queue }
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    /// Twice the screen's height, so a screen-sized window can scroll down it.
    private let page: [UInt8]
    private var frameNumber = 0
    private var random = Random(state: 0x853c_49e6_748f_ea9b)

    init(source: LKRTCVideoSource) {
        gate = CallFrameGate(source: source, queue: DispatchQueue(label: "screen-source"))
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: Self.width,
            kCVPixelBufferHeightKey: Self.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        var random = Random(state: 0x2545_f491_4f6c_dd1d)
        let markCount = (Self.width / 8 + 1) * (2 * Self.height / 24 + 1)
        let marks = (0..<markCount).map { _ in random.next() % 3 != 0 }
        page = (0..<(2 * Self.width * Self.height)).map { index in
            let row = index / Self.width
            let column = index % Self.width
            let inLine = row % 24 < 14 && column % 8 < 6 && column > 30 && column < Self.width - 30
            return inLine && marks[(row / 24) * (Self.width / 8) + column / 8] ? 30 : 235
        }
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 120))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        gate.startResending()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        gate.stopResending()
    }

    /// As `CallScreenMedia.limit(to:)` sets it.
    func setMaxFramesPerSecond(_ rate: Int) {
        gate.setMaxFramesPerSecond(rate)
    }

    /// Two ticks in five bring a frame.
    private func tick() {
        if random.next() % 5 < 2 {
            sendFrame()
        }
    }

    private func sendFrame() {
        guard let pool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        frameNumber += 1
        let top = frameNumber * 4 % Self.height
        CVPixelBufferLockBaseAddress(buffer, [])
        if let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self),
           let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            page.withUnsafeBufferPointer { page in
                guard let start = page.baseAddress else { return }
                for row in 0..<Self.height {
                    (luma + row * lumaRow).update(from: start + (top + row) * Self.width, count: Self.width)
                }
            }
            for row in Self.videoRows {
                for column in 0..<Self.width {
                    luma[row * lumaRow + column] = 64 &+ UInt8(truncatingIfNeeded: random.next()) % 128
                }
            }
            let chromaBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1)
            memset(chroma, 128, chromaBytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        gate.take(LKRTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0)
    }
}

/// xorshift64, fast enough to make a frame of grain every 33 ms.
nonisolated struct Random {
    var state: UInt64

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// A microphone for WebRTC that plays 1 s of a speech-like sound, then 1 s of silence, by turns,
/// in 10 ms buffers of 48 kHz mono, and pulls the partner's audio out at the same pace.
nonisolated final class FakeMicrophone: NSObject, LKRTCAudioDevice, @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let framesPerBuffer = 480

    static func isSpeech(at seconds: Double) -> Bool {
        Int(seconds) % 2 == 0
    }

    private let lock = NSLock()
    private var delegate: (any LKRTCAudioDeviceDelegate)?
    private var thread: Thread?
    private var recording = false
    private var playing = false
    private var framesDelivered = 0

    /// How far into its sound the microphone is.
    var seconds: Double {
        lock.withLock { Double(framesDelivered) / Self.sampleRate }
    }

    let deviceInputSampleRate = sampleRate
    let inputIOBufferDuration = 0.01
    let inputNumberOfChannels = 1
    let inputLatency = 0.0
    let deviceOutputSampleRate = sampleRate
    let outputIOBufferDuration = 0.01
    let outputNumberOfChannels = 1
    let outputLatency = 0.0
    var isInitialized: Bool { lock.withLock { delegate != nil } }
    var isPlayoutInitialized: Bool { isInitialized }
    var isRecordingInitialized: Bool { isInitialized }
    var isPlaying: Bool { lock.withLock { playing } }
    var isRecording: Bool { lock.withLock { recording } }

    func initialize(with delegate: any LKRTCAudioDeviceDelegate) -> Bool {
        lock.withLock { self.delegate = delegate }
        return true
    }

    func terminateDevice() -> Bool {
        lock.withLock {
            delegate = nil
            recording = false
            playing = false
        }
        return true
    }

    func initializePlayout() -> Bool { true }
    func initializeRecording() -> Bool { true }

    func startPlayout() -> Bool {
        lock.withLock { playing = true }
        startThread()
        return true
    }

    func stopPlayout() -> Bool {
        lock.withLock { playing = false }
        return true
    }

    func startRecording() -> Bool {
        lock.withLock { recording = true }
        startThread()
        return true
    }

    func stopRecording() -> Bool {
        lock.withLock { recording = false }
        return true
    }

    /// WebRTC expects recorded audio on one thread, so one thread runs both directions.
    private func startThread() {
        lock.lock()
        defer { lock.unlock() }
        guard thread == nil else { return }
        let thread = Thread { [weak self] in self?.run() }
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    private func run() {
        var samples = [Int16](repeating: 0, count: Self.framesPerBuffer)
        var next = Date()
        while true {
            let (delegate, recording, playing, firstFrame) = lock.withLock {
                (delegate, recording, playing, framesDelivered)
            }
            guard let delegate else { return }
            var flags = AudioUnitRenderActionFlags()
            var timestamp = AudioTimeStamp()
            timestamp.mSampleTime = Double(firstFrame)
            timestamp.mFlags = .sampleTimeValid
            if recording {
                for index in samples.indices {
                    samples[index] = Self.sample(at: Double(firstFrame + index) / Self.sampleRate)
                }
                Self.withBufferList(&samples) { list in
                    let frames = UInt32(Self.framesPerBuffer)
                    _ = delegate.deliverRecordedData(&flags, &timestamp, 1, frames, list, nil, nil)
                }
                lock.withLock { framesDelivered += Self.framesPerBuffer }
            }
            if playing {
                var output = [Int16](repeating: 0, count: Self.framesPerBuffer)
                Self.withBufferList(&output) { list in
                    _ = delegate.getPlayoutData(&flags, &timestamp, 0, UInt32(Self.framesPerBuffer), list)
                }
            }
            next += 0.01
            Thread.sleep(until: next)
        }
    }

    private static func withBufferList(
        _ samples: inout [Int16],
        _ body: (UnsafeMutablePointer<AudioBufferList>) -> Void
    ) {
        samples.withUnsafeMutableBytes { bytes in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
            body(&list)
        }
    }

    /// A voice-like sound: a gliding 120 to 180 Hz pitch with harmonics that fall off, shaped
    /// into syllables four times a second, or nothing in a silent second.
    private static func sample(at time: Double) -> Int16 {
        guard isSpeech(at: time) else { return 0 }
        let pitch = 150 + 30 * sin(2 * .pi * 1.3 * time)
        let phase = 2 * .pi * (150 * time - 30 / (2 * .pi * 1.3) * cos(2 * .pi * 1.3 * time))
        var value = 0.0
        for harmonic in 1...12 where Double(harmonic) * pitch < 4_000 {
            value += sin(Double(harmonic) * phase) / Double(harmonic)
        }
        let syllable = 0.2 + 0.8 * abs(sin(2 * .pi * 2 * time))
        return Int16(max(-1, min(1, 0.25 * syllable * value)) * Double(Int16.max))
    }
}

/// Stands in for app types whose files need iOS (`CallAudio`'s session, `CallPowerState`'s
/// UIKit, `CallCameraEffects`' camera, `CallEndReason`'s whole call model), which the call's
/// stats types name. The probe's fake microphone plays and records.
nonisolated enum CallAudio {
    struct EngineState: Sendable {
        var isPlaying: Bool
        var isRecording: Bool
    }

    // swiftlint:disable:next async_without_await
    static func engineState() async -> EngineState { EngineState(isPlaying: true, isRecording: true) }
}

nonisolated struct CallPowerState: Equatable, Sendable {
    var thermalState: ProcessInfo.ThermalState
    var isLowPowerMode: Bool
    var batteryLevel: Float?
    var isPluggedIn: Bool
}

nonisolated enum CallCameraEffects {
    struct Flags: Encodable, Equatable, Sendable {}
}

nonisolated enum CallEndReason: Equatable, Sendable {
    case hungUp, noAnswer, couldNotRing, missed, answeredElsewhere, declinedElsewhere, movedElsewhere
    case failed(CallFailure)
}

nonisolated enum CallFailure: Equatable, Sendable {
    case offline, couldNotConnect, microphoneDenied, notPartner, other
}
// One script, so scripts/call-media-probe compiles it with only the app files it checks.
// swiftlint:disable:this file_length
