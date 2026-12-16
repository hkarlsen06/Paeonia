import SwiftUI

/// The two people at the top of the join and restore screens: this person's photo
/// and the partner's, leaning in toward each other with a heart where they meet.
/// While the person waits for the partner's answer, the heart beats softly.
struct PairingCouplePhotos: View {
    let ownName: String
    let ownPhotoAssetID: UUID?
    let partnerName: String
    let partnerPhotoAssetID: UUID?
    /// Loads the partner's photo on the join screen, where it comes from a signed
    /// link instead of an asset. Nil uses the app's photo provider.
    var partnerPhotoProvider: (any ProfilePhotoImageProviding)?
    var isWaiting = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PairingHeartTravel.self) private var travel: PairingHeartTravel?

    /// Photos don't need to grow with the text, so at the largest text sizes they
    /// shrink to leave the words more room.
    private var avatarSize: CGFloat { dynamicTypeSize.isAccessibilitySize ? 84 : 104 }
    private var ringWidth: CGFloat { 4 }
    private var heartSize: CGFloat { avatarSize * 0.44 }

    var body: some View {
        HStack(spacing: -avatarSize * 0.16) {
            avatar(name: ownName, photo: ownPhotoAssetID, tint: .paeoniaMe, provider: nil)
                .rotationEffect(.degrees(-6))
            avatar(
                name: partnerName, photo: partnerPhotoAssetID, tint: .paeoniaPartner, provider: partnerPhotoProvider
            )
                .rotationEffect(.degrees(6))
        }
        .overlay(alignment: .bottom) {
            heart
                .opacity(travel?.trip == nil ? 1 : 0)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    travel?.source = frame
                }
                .onScrollVisibilityChange(threshold: 0.8) { travel?.isVisible = $0 }
                .offset(y: heartSize * 0.3)
        }
        .padding(.bottom, heartSize * 0.3)
        // The title under it names both people.
        .accessibilityHidden(true)
    }

    private func avatar(
        name: String, photo: UUID?, tint: Color, provider: (any ProfilePhotoImageProviding)?
    ) -> some View {
        PaeoniaProfilePhotoAvatar(
            mediaAssetID: photo,
            name: name,
            tint: tint,
            size: avatarSize,
            profilePhotoProvider: provider
        )
        .padding(ringWidth)
        .background(.paeoniaBackgroundPrimary, in: Circle())
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 6)
    }

    @ViewBuilder
    private var heart: some View {
        let image = PairingPhotoHeart(size: heartSize)
        if isWaiting, !reduceMotion, scenePhase == .active {
            image.phaseAnimator([1, 1.12]) { content, scale in
                content.scaleEffect(scale)
            } animation: { _ in
                PaeoniaMotion.standardCurve(duration: 0.8)
            }
        } else {
            image
        }
    }
}

struct PairingPhotoHeart: View {
    let size: CGFloat

    var body: some View {
        Image(.homeHeart)
            .resizable()
            .accessibilityHidden(true)
            .scaledToFit()
            .frame(width: size, height: size)
            .shadow(color: PaeoniaPalette.petalLight.paeoniaShade(.medium), radius: 10, y: 4)
    }
}
