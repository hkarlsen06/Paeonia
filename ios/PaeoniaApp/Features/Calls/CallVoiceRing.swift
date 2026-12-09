import SwiftUI

/// A ring around the partner's face that grows with how loudly they speak. It reads the voice
/// 20 times a second itself, so only the ring redraws, not the call screen.
struct CallVoiceRing: View {
    let engine: any CallEngineActions
    let avatarSize: CGFloat
    /// The ring at full voice, which is the frame the call screen gives its decoration.
    let glowSize: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var meter = CallVoiceMeter()
    @State private var level = 0.0

    /// Where Reduce Motion holds the ring, so only its opacity moves.
    private static let stillScale: CGFloat = 0.85

    private var scale: CGFloat {
        if reduceMotion { return Self.stillScale }
        let quiet = avatarSize / glowSize
        return quiet + (1 - quiet) * level
    }

    var body: some View {
        ZStack {
            Circle().fill(Color.paeoniaPartner.paeoniaShade(.soft))
            Circle().strokeBorder(Color.paeoniaPartner.paeoniaShade(.strong), lineWidth: 2.5)
        }
        .scaleEffect(scale)
        .opacity(reduceMotion ? level : 1)
        .animation(.linear(duration: 0.05), value: level)
        .accessibilityHidden(true)
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else {
                level = 0
                return
            }
            while !Task.isCancelled {
                level = meter.add(await engine.readPartnerVoice())
                try? await Task.sleep(for: CallVoiceMeter.interval)
            }
        }
    }
}
