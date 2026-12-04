import AVFoundation

/// Whether the camera's format supports the effects iOS draws itself, and which of them run.
/// The person turns them on in Control Center, and Paeonia's `voip` background mode makes
/// Portrait, Center Stage and reactions available without an Info.plist key.
nonisolated struct CallCameraEffects: Equatable, Sendable {
    struct Flags: Encodable, Equatable, Sendable {
        let portrait: Bool
        let centerStage: Bool
        let studioLight: Bool
        let reactions: Bool

        var line: String {
            "portrait \(portrait) center stage \(centerStage) studio light \(studioLight) reactions \(reactions)"
        }

        /// System camera effects that add sustained GPU/Neural Engine load during a call.
        var hasHeatAdding: Bool {
            portrait || centerStage || studioLight
        }

        enum CodingKeys: String, CodingKey {
            case portrait
            case centerStage = "center_stage"
            case studioLight = "studio_light"
            case reactions
        }
    }

    let supported: Flags
    let active: Flags

    init(device: AVCaptureDevice) {
        let format = device.activeFormat
        supported = Flags(
            portrait: format.isPortraitEffectSupported,
            centerStage: format.isCenterStageSupported,
            studioLight: format.isStudioLightSupported,
            reactions: format.reactionEffectsSupported
        )
        active = Flags(
            portrait: device.isPortraitEffectActive,
            centerStage: device.isCenterStageActive,
            studioLight: device.isStudioLightActive,
            // True when reactions are on and the format supports them.
            reactions: device.canPerformReactionEffects
        )
    }
}
