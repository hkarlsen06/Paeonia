import SwiftUI

/// Setup's first step: what a couple shares slides into the envelope, and the
/// envelope seals.
struct EncryptionSealingArt: View {
    private static let shared = ["bubble.left.and.bubble.right.fill", "photo.fill", "text.bubble.fill"]
    private static let sealed = EncryptionLetterPose(
        letterInside: true, flapOpen: false, flapBehind: false, sealOn: true
    )

    @State private var pose = EncryptionLetterPose()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pose = reduceMotion ? Self.sealed : pose
        return EncryptionEnvelopeScene(
            pose: pose, paperAspect: 0.5, maxEnvelopeWidth: 230, holdsOpenHeight: true
        ) { size in
            HStack(spacing: size.width * 0.1) {
                ForEach(Self.shared, id: \.self) { symbol in
                    Image(systemName: symbol)
                        .accessibilityHidden(true)
                        .font(.system(size: size.width * 0.14, weight: .semibold))
                        .foregroundStyle(PaeoniaPalette.petalWarm)
                }
            }
            .padding(.top, size.height * 0.2)
        }
        .modifier(EncryptionFloat(enabled: !reduceMotion))
        .task { await seal() }
    }

    /// The same steps as sealing the example, after the screen's entrance.
    private func seal() async {
        // Store the end too, in case Reduce Motion is turned off while this shows.
        guard !reduceMotion else {
            pose = Self.sealed
            return
        }
        guard await pause(0.9) else { return }
        withAnimation(PaeoniaMotion.envelopeFlap) { pose.letterInside = true }
        guard await pause(0.3) else { return }
        pose.flapBehind = false
        withAnimation(PaeoniaMotion.envelopeFlap) { pose.flapOpen = false }
        guard await pause(0.3) else { return }
        withAnimation(.spring(duration: 0.4, bounce: 0.35)) { pose.sealOn = true }
    }
}

/// Setup's last step: the key flies into iCloud and settles there.
struct EncryptionKeyArt: View {
    @ScaledMetric(relativeTo: .largeTitle) private var side: CGFloat = 150
    @State private var stored = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = min(side, 200)
        let stored = stored || reduceMotion
        return ZStack {
            // Paper-white like the envelope, so the two steps read as one set.
            Image(systemName: "icloud.fill")
                .accessibilityHidden(true)
                .font(.system(size: side * 0.8))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.paeoniaEnvelopePaper, PaeoniaPalette.petalPale],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 10, y: 6)
            Image(systemName: "key.horizontal.fill")
                .accessibilityHidden(true)
                .font(.system(size: side * 0.3, weight: .semibold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [PaeoniaPalette.gold, PaeoniaPalette.orange], startPoint: .top, endPoint: .bottom
                    )
                )
                .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 3, y: 2)
                .rotationEffect(.degrees(stored ? -20 : -50))
                .offset(x: stored ? 0 : -side * 0.7, y: stored ? side * 0.06 : side * 0.35)
                .opacity(stored ? 1 : 0)
        }
        .frame(width: side * 1.1, height: side * 0.8)
        .background {
            RadialGradient(
                colors: [PaeoniaPalette.gold.paeoniaShade(stored ? .soft : .faint), .clear],
                center: .center, startRadius: 0, endRadius: side * 0.6
            )
            .frame(width: side * 1.5, height: side * 1.2)
            .blendMode(.screen)
        }
        .modifier(EncryptionFloat(enabled: !reduceMotion))
        .task {
            guard !reduceMotion else {
                self.stored = true
                return
            }
            guard await pause(0.6) else { return }
            withAnimation(.spring(duration: 0.6, bounce: 0.3)) { self.stored = true }
        }
    }
}

/// Waits, and says whether the art should go on: leaving the screen cancels it.
private func pause(_ seconds: TimeInterval) async -> Bool {
    try? await Task.sleep(for: .seconds(seconds))
    return !Task.isCancelled
}
