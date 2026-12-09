import SwiftUI

struct PairingCelebrationHeartCore: View {
    var body: some View {
        ZStack {
            heart
                .foregroundStyle(PaeoniaPalette.pink.paeoniaShade(.soft))
                .blur(radius: 16)
                .scaleEffect(1.12)
            heart
                .foregroundStyle(LinearGradient(
                    stops: [
                        .init(color: .paeoniaTextPrimary, location: 0),
                        .init(color: PaeoniaPalette.pink, location: 0.3),
                        .init(color: .paeoniaPartner, location: 0.65),
                        .init(color: PaeoniaPalette.petalLight, location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Ellipse()
                        .fill(.paeoniaTextPrimary.paeoniaShade(.medium))
                        .frame(width: 23, height: 13)
                        .rotationEffect(.degrees(-35))
                        .blur(radius: 7)
                        .offset(x: -16, y: -13)
                        .mask(heart)
                }
                .shadow(color: PaeoniaPalette.petalLight.paeoniaShade(.soft), radius: 8, y: 5)
        }
        .frame(width: 168, height: 168)
        .accessibilityHidden(true)
    }

    private var heart: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: PairingCelebrationTiming.heartSize, weight: .regular))
            .accessibilityHidden(true)
    }
}
