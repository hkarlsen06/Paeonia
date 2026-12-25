import SwiftUI

/// How dim the quiet screen draws the call (`CallQuietMode`). Each level keeps text at 4.5:1 or more on its ground.
enum CallQuietLook {
    static let name = 0.72
    static let line = 0.56
    /// The partner's time, the arrow and the ••• button.
    static let rest = 0.55
    static let picture = 0.6
    static let pictureColor = 0.88
    /// The ring of a partner who can be heard and says nothing, and the web while the phones look for each other.
    static let ring = 0.45

    static let ground = PaeoniaPalette.plumDeep.mix(with: PaeoniaPalette.plumShadow, by: 0.4)

    static let change = PaeoniaMotion.standardCurve(duration: 0.7)

    /// The largest text that leaves room for the wide button's words and the partner at once.
    static func largestText(on display: CGSize) -> DynamicTypeSize {
        display.height > 0 && display.height < 750 ? .accessibility1 : .accessibility2
    }

    /// A light that fades out without an edge.
    static func glow(_ color: Color, at center: UnitPoint = .center, radius: CGFloat) -> RadialGradient {
        let falloff: [(Double, Double)] = [(0, 1), (0.2, 0.89), (0.4, 0.6), (0.6, 0.29), (0.8, 0.07), (1, 0)]
        return RadialGradient(
            stops: falloff.map { .init(color: color.opacity($0.1), location: $0.0) },
            center: center, startRadius: 0, endRadius: radius)
    }
}

/// The dark ground of the quiet screen, over the call's own. Light rises from the person's end of the phone while the
/// partner can hear them, which shows from across a bed.
struct CallQuietGround: View {
    let microphone: CallQuietMicrophone

    var body: some View {
        ConcentricRectangle(corners: .concentric, isUniform: true)
            .fill(CallQuietLook.ground)
            .overlay {
                GeometryReader { proxy in
                    CallQuietLook.glow(
                        PaeoniaPalette.plumRaised, at: UnitPoint(x: 0.5, y: 0), radius: 1.2 * proxy.size.width)
                        .opacity(0.5)
                    CallQuietLook.glow(
                        PaeoniaPalette.petalPressed.mix(with: PaeoniaPalette.plum, by: 0.35),
                        at: UnitPoint(x: 0.5, y: 1.02), radius: min(520, 1.2 * proxy.size.width))
                        .opacity(light)
                }
            }
            .clipShape(ConcentricRectangle(corners: .concentric, isUniform: true))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(CallQuietLook.change, value: microphone)
    }

    private var light: Double { microphone == .heard ? 0.75 : 0 }
}

/// The light behind the partner's picture on the quiet screen: faint while they are quiet, and warm while they talk.
struct CallQuietHalo: View {
    let partnerTalks: Bool

    var body: some View {
        ZStack {
            disc(PaeoniaPalette.plumRaised, diameter: 760).opacity(partnerTalks ? 0 : 0.9)
            disc(PaeoniaPalette.petalPressed.mix(with: PaeoniaPalette.plum, by: 0.45), diameter: 660)
                .opacity(partnerTalks ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func disc(_ color: Color, diameter: CGFloat) -> some View {
        Circle()
            .fill(CallQuietLook.glow(color, radius: diameter / 2))
            .frame(width: diameter, height: diameter)
    }
}

extension CallSession {
    /// What the quiet screen says under the partner's name in place of the call's time. Nil while the call has
    /// something of its own to say there, such as that it looks for the partner's phone.
    func quietLine(partnerName: String) -> LocalizedStringResource? {
        guard showsQuiet, case .active = phase, hasAudio else { return nil }
        return switch (isMuted, isPartnerMuted) {
        case (true, true): .callsQuietBothMuted
        case (false, true): .callsPartnerMuted(partnerName)
        case (true, false): .callsQuietHearsPartner(partnerName)
        case (false, false): .callsQuietHearEachOther
        }
    }
}

extension CallQuietMicrophone {
    func title(partnerName: String) -> LocalizedStringResource {
        switch self {
        case .off: .callsQuietMicrophoneOff
        case .heard: .callsQuietMicrophoneHeard(partnerName)
        case .onUnheard: .callsQuietMicrophoneOn
        }
    }

    /// What a touch does.
    var hint: LocalizedStringResource {
        switch self {
        case .off: .callsQuietMicrophoneOffHint
        case .heard: .callsQuietMicrophoneHeardHint
        case .onUnheard: .callsQuietMicrophoneTurnOff
        }
    }
}
