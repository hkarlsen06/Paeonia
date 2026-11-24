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
        case other

        init(_ reason: CallEndReason) {
            self = switch reason {
            case .hungUp: .hungUp
            case .noAnswer, .couldNotRing: .noAnswer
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
            case .notPartner: .notPartner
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
    let videoSentSeconds: Double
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
    /// The camera's and the shared screens' numbers are left out when that video did not run.
    let videoSentFramesPerSecond: Double?
    let videoLimits: Limits?
    let screenSentSeconds: Double?
    let screenCapturedFramesPerSecond: Double?
    let screenSentFramesPerSecond: Double?
    let screenSourceFramesPerSecond: Double?
    let screenSentWidth: Int?
    let screenSentHeight: Int?
    let screenLimits: Limits?
    let screenEncodeMilliseconds: Double?
    let screenQuantizer: Double?
    let screenKeyFramesPerMinute: Double?
    let screenEncoder: String?
    let screenPowerEfficientEncoder: Bool?
    let screenPixelFormat: String?
    let screenReceivedSeconds: Double?
    let screenReceivedFramesPerSecond: Double?
    let screenFramesDropped: Int?
    let screenFreezes: Int?
    let screenDecodeMilliseconds: Double?
    /// The camera's and the screen's encoders together, for the whole call.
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
        case videoSentSeconds = "video_sent_seconds"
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
        case videoSentFramesPerSecond = "video_sent_fps"
        case videoLimits = "video_limits"
        case screenSentSeconds = "screen_sent_seconds"
        case screenCapturedFramesPerSecond = "screen_captured_fps"
        case screenSentFramesPerSecond = "screen_sent_fps"
        case screenSourceFramesPerSecond = "screen_source_fps"
        case screenSentWidth = "screen_sent_width"
        case screenSentHeight = "screen_sent_height"
        case screenLimits = "screen_limits"
        case screenEncodeMilliseconds = "screen_encode_ms"
        case screenQuantizer = "screen_qp"
        case screenKeyFramesPerMinute = "screen_key_frames_per_minute"
        case screenEncoder = "screen_encoder"
        case screenPowerEfficientEncoder = "screen_power_efficient_encoder"
        case screenPixelFormat = "screen_pixel_format"
        case screenReceivedSeconds = "screen_received_seconds"
        case screenReceivedFramesPerSecond = "screen_received_fps"
        case screenFramesDropped = "screen_frames_dropped"
        case screenFreezes = "screen_freezes"
        case screenDecodeMilliseconds = "screen_decode_ms"
        case encoderResets = "encoder_resets"
        case encoderFailedFrames = "encoder_failed_frames"
        case encoderDroppedFrames = "encoder_dropped_frames"
    }
}
