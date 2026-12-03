import AVFoundation
import Foundation

/// The report `calls:report_call_quality` stores. Facts about the connection and the phone only. A field this
/// phone could not measure is left out.
nonisolated struct CallQualityReport: Encodable, Equatable, Sendable {
    enum EndReason: String, Encodable, Sendable {
        case hungUp = "hung_up"
        case noAnswer = "no_answer"
        case missed
        case answeredElsewhere = "answered_elsewhere"
        case declinedElsewhere = "declined_elsewhere"
        case movedElsewhere = "moved_elsewhere"
        case offline
        case couldNotConnect = "could_not_connect"
        case microphoneDenied = "microphone_denied"
        case notPartner = "not_partner"
        case tooManyCalls = "too_many_calls"
        case relayUnavailable = "relay_unavailable"
        case other

        init(_ reason: CallEndReason) {
            self = switch reason {
            case .hungUp: .hungUp
            case .noAnswer, .couldNotRing, .partnerCouldNotAnswer: .noAnswer
            case .missed: .missed
            case .answeredElsewhere: .answeredElsewhere
            case .declinedElsewhere: .declinedElsewhere
            case .movedElsewhere: .movedElsewhere
            case let .failed(failure): Self(failure)
            }
        }

        init(_ failure: CallFailure) {
            self = switch failure {
            case .offline: .offline
            case .couldNotConnect: .couldNotConnect
            case .microphoneDenied: .microphoneDenied
            case .notPartner, .oldName: .notPartner
            case .tooManyCalls: .tooManyCalls
            case .relayUnavailable: .relayUnavailable
            case .other: .other
            }
        }
    }

    enum Path: String, Encodable, Sendable {
        case direct
        case turn
    }

    /// WebRTC's `networkType` of this phone's candidates. A name WebRTC adds later counts as unknown.
    enum NetworkType: String, Encodable, Sendable {
        case wifi
        case cellular
        case ethernet
        case vpn
        case unknown

        init(_ name: String) {
            self = Self(rawValue: name) ?? .unknown
        }
    }

    enum MicrophoneMode: String, Encodable, Sendable {
        case standard
        case wideSpectrum = "wide_spectrum"
        case voiceIsolation = "voice_isolation"
        case other

        init(_ mode: AVCaptureDevice.MicrophoneMode) {
            self = switch mode {
            case .standard: .standard
            case .wideSpectrum: .wideSpectrum
            case .voiceIsolation: .voiceIsolation
            @unknown default: .other
            }
        }
    }

    /// The seconds the phone spent in each thermal state during the call.
    struct ThermalSeconds: Encodable, Equatable, Sendable {
        let nominal: Double
        let fair: Double
        let serious: Double
        let critical: Double

        init(_ secondsPerHeat: [Heat: Double]) {
            nominal = secondsPerHeat[.nominal, default: 0].rounded()
            fair = secondsPerHeat[.fair, default: 0].rounded()
            serious = secondsPerHeat[.serious, default: 0].rounded()
            critical = secondsPerHeat[.critical, default: 0].rounded()
        }
    }

    enum Heat: String, Encodable, Sendable {
        case nominal
        case fair
        case serious
        case critical

        init(_ state: ProcessInfo.ThermalState) {
            self = switch state {
            case .nominal: .nominal
            case .fair: .fair
            case .serious: .serious
            case .critical: .critical
            @unknown default: .critical
            }
        }
    }

    /// What kept a video encoder from sending more, as WebRTC's `qualityLimitationReason` says.
    enum Limit: String, Sendable {
        case cpu
        case bandwidth
        case other
        case none

        init(_ reason: String) {
            self = Self(rawValue: reason) ?? .other
        }
    }

    /// The percent of the time a stream sent in which each limit held, or of its samples when WebRTC
    /// gives no durations. Rounding can make the sum 99 or 101.
    struct Limits: Encodable, Equatable, Sendable {
        let cpu: Int
        let bandwidth: Int
        let other: Int
        let none: Int

        /// Nil when nothing was measured.
        init?(_ amountPerLimit: [Limit: Double]) {
            let total = amountPerLimit.values.reduce(0, +)
            guard total > 0 else { return nil }
            func percent(_ limit: Limit) -> Int {
                Int((amountPerLimit[limit, default: 0] / total * 100).rounded())
            }
            cpu = percent(.cpu)
            bandwidth = percent(.bandwidth)
            other = percent(.other)
            none = percent(.none)
        }
    }

    let endReason: EndReason
    /// The call was answered, here or, on the caller's phone, by the partner.
    let answered: Bool
    let answeredOnLockedPhone: Bool?
    /// The first sound, in milliseconds from the answer. A packet is not sound, because mute and
    /// silence send packets too, so each step has its own field.
    let answerToAudioActivatedMilliseconds: Int?
    let answerToRecordingMilliseconds: Int?
    let answerToAudioSentMilliseconds: Int?
    let answerToAudioReceivedMilliseconds: Int?
    let answerToAudioPlayedMilliseconds: Int?
    let mediaConnected: Bool
    let answerToConnectedMilliseconds: Int?
    let path: Path?
    let reconnects: Int
    let reconnectingSeconds: Double
    let longestReconnectSeconds: Double
    let networkChanges: Int
    let pathSwitches: Int?
    let networkTypes: [NetworkType]?
    let audioInterruptions: Int?
    let audioInterruptionMilliseconds: Int?
    let audioConcealedPercent: Double?
    let medianRoundTripMilliseconds: Double?
    let audioLossPercent: Double?
    let videoLossPercent: Double?
    /// The seconds in which any of the partner's video arrived.
    let videoReceivedSeconds: Double
    let hottestThermalState: Heat
    let thermalSeconds: ThermalSeconds
    let secondsUntilSerious: Double?
    let batteryStartPercent: Int?
    let batteryEndPercent: Int?
    let unpluggedSeconds: Double?
    let lowPowerMode: Bool
    let microphoneModePreferred: MicrophoneMode?
    let microphoneModeActive: MicrophoneMode?
    let cameraEffectsSupported: CallCameraEffects.Flags?
    let cameraEffectsActive: CallCameraEffects.Flags?
    let appBuild: String
    /// A stream that did not run is left out of the two records.
    let videoSent: ByRole<SentVideo>?
    let videoReceived: ByRole<ReceivedVideo>?
    /// ScreenCaptureKit's side of this phone's share, which no stream stat has.
    let screenCapturedFramesPerSecond: Double?
    let screenPixelFormat: String?
    /// Every video encoder together, for the whole call.
    let encoderResets: Int?
    let encoderFailedFrames: Int?
    let encoderDroppedFrames: Int?

    enum CodingKeys: String, CodingKey {
        case endReason = "end_reason"
        case answered
        case answeredOnLockedPhone = "answered_on_locked_phone"
        case answerToAudioActivatedMilliseconds = "answer_to_audio_activated_ms"
        case answerToRecordingMilliseconds = "answer_to_recording_ms"
        case answerToAudioSentMilliseconds = "answer_to_audio_sent_ms"
        case answerToAudioReceivedMilliseconds = "answer_to_audio_received_ms"
        case answerToAudioPlayedMilliseconds = "answer_to_audio_played_ms"
        case mediaConnected = "media_connected"
        case answerToConnectedMilliseconds = "answer_to_connected_ms"
        case path
        case reconnects
        case reconnectingSeconds = "reconnecting_seconds"
        case longestReconnectSeconds = "longest_reconnect_seconds"
        case networkChanges = "network_changes"
        case pathSwitches = "path_switches"
        case networkTypes = "network_types"
        case audioInterruptions = "audio_interruptions"
        case audioInterruptionMilliseconds = "audio_interruption_ms"
        case audioConcealedPercent = "audio_concealed_percent"
        case medianRoundTripMilliseconds = "median_rtt_ms"
        case audioLossPercent = "audio_loss_percent"
        case videoLossPercent = "video_loss_percent"
        case videoReceivedSeconds = "video_received_seconds"
        case hottestThermalState = "hottest_thermal_state"
        case thermalSeconds = "thermal_seconds"
        case secondsUntilSerious = "seconds_until_serious"
        case batteryStartPercent = "battery_start_percent"
        case batteryEndPercent = "battery_end_percent"
        case unpluggedSeconds = "unplugged_seconds"
        case lowPowerMode = "low_power_mode"
        case microphoneModePreferred = "microphone_mode_preferred"
        case microphoneModeActive = "microphone_mode_active"
        case cameraEffectsSupported = "camera_effects_supported"
        case cameraEffectsActive = "camera_effects_active"
        case appBuild = "app_build"
        case videoSent = "video_sent"
        case videoReceived = "video_received"
        case screenCapturedFramesPerSecond = "screen_captured_fps"
        case screenPixelFormat = "screen_pixel_format"
        case encoderResets = "encoder_resets"
        case encoderFailedFrames = "encoder_failed_frames"
        case encoderDroppedFrames = "encoder_dropped_frames"
    }
}

nonisolated extension CallQualityReport {
    /// One video stream this phone sent, in the intervals in which it sent. `fps` and `sourceFps` are
    /// medians of 2-second samples of the frames the encoder sent and was given, `encodeMilliseconds`
    /// the average time per frame and `quantizer` the average quantizer. `limits` are the percent of
    /// the sending time in which each limit held.
    struct SentVideo: Encodable, Equatable, Sendable {
        let seconds: Double
        let fps: Double?
        let sourceFps: Double?
        let width: Int?
        let height: Int?
        let limits: Limits?
        let encodeMilliseconds: Double?
        let quantizer: Double?
        let keyFramesPerMinute: Double?
        let encoder: String?
        let powerEfficientEncoder: Bool?

        enum CodingKeys: String, CodingKey {
            case seconds
            case fps
            case sourceFps = "source_fps"
            case width
            case height
            case limits
            case encodeMilliseconds = "encode_ms"
            case quantizer = "qp"
            case keyFramesPerMinute = "key_frames_per_minute"
            case encoder
            case powerEfficientEncoder = "power_efficient_encoder"
        }
    }

    /// One of the partner's video streams as this phone received it, in the intervals in which it arrived.
    struct ReceivedVideo: Encodable, Equatable, Sendable {
        let seconds: Double
        let fps: Double?
        let framesDropped: Int
        let freezes: Int
        let decodeMilliseconds: Double?

        enum CodingKeys: String, CodingKey {
            case seconds
            case fps
            case framesDropped = "frames_dropped"
            case freezes
            case decodeMilliseconds = "decode_ms"
        }
    }

    /// A value for each video role that has one, under the role's report key (`CallVideoRole.reportKey`).
    struct ByRole<Value: Encodable & Equatable & Sendable>: Encodable, Equatable, Sendable {
        let values: [CallVideoRole: Value]

        /// Nil when no role has a value, which leaves the field out.
        init?(_ value: (CallVideoRole) -> Value?) {
            let values = Dictionary(uniqueKeysWithValues: CallVideoRole.allCases.compactMap { role in
                value(role).map { (role, $0) }
            })
            guard !values.isEmpty else { return nil }
            self.values = values
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            for (role, value) in values {
                try container.encode(value, forKey: Key(role))
            }
        }

        private struct Key: CodingKey {
            let stringValue: String
            let intValue: Int? = nil

            init(_ role: CallVideoRole) {
                stringValue = role.reportKey
            }

            init?(stringValue: String) {
                self.stringValue = stringValue
            }

            init?(intValue _: Int) {
                nil
            }
        }
    }
}
