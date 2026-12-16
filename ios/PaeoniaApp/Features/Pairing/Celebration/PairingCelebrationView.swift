import Foundation
import SwiftUI

/// The cinematic moment shown the instant two people become linked.
///
/// The whole intro plays only when `playsIntro` is true and Reduce Motion is off.
/// Otherwise the final, settled state is shown immediately so the screen never
/// looks broken and the moment is never replayed on an ordinary app open.
///
/// A tap anywhere, or the VoiceOver "Skip animation" action, ends the intro early.
/// When the partner's name is not known yet, the intro waits for it for a moment.
/// `PairingCelebrationTimeline` runs the script; this view renders its state.
struct PairingCelebrationView: View {
    private static let coordinateSpace = "pairingCelebration"
    /// Seconds from the start of `linking` until the partner's avatar has glided into its slot.
    private static let landingTime: TimeInterval = 0.45

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.launchContentRevealed) private var launchContentRevealed
    @Environment(\.petalShower) private var petalShower
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var timeline: PairingCelebrationTimeline
    @State private var currentPhoto = PairingProfilePhoto()
    @State private var partnerPhoto: PairingProfilePhoto
    @State private var partnerSlot: CGRect = .zero

    let currentDisplayName: String?
    let currentProfilePhotoAssetID: UUID?
    let partnerDisplayName: String?
    let partnerProfilePhotoAssetID: UUID?
    let playsIntro: Bool
    /// The two came back together through a restore, so VoiceOver says so.
    let isReunion: Bool
    /// The last button. It names the partner's gift when one is waiting.
    let dismissTitle: LocalizedStringResource
    let onIntroComplete: () -> Void
    let onDismiss: () -> Void
    private let profilePhotoProvider: (any ProfilePhotoImageProviding)?

    init(
        currentDisplayName: String?,
        currentProfilePhotoAssetID: UUID? = nil,
        partnerDisplayName: String? = nil,
        partnerProfilePhotoAssetID: UUID? = nil,
        playsIntro: Bool,
        isReunion: Bool = false,
        dismissTitle: LocalizedStringResource = .pairingCelebrationGetStartedButton,
        profilePhotoProvider: (any ProfilePhotoImageProviding)? = nil,
        onIntroComplete: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.currentDisplayName = currentDisplayName
        self.currentProfilePhotoAssetID = currentProfilePhotoAssetID
        self.partnerDisplayName = partnerDisplayName
        self.partnerProfilePhotoAssetID = partnerProfilePhotoAssetID
        self.playsIntro = playsIntro
        self.isReunion = isReunion
        self.dismissTitle = dismissTitle
        self.onIntroComplete = onIntroComplete
        self.onDismiss = onDismiss
        self.profilePhotoProvider = profilePhotoProvider ?? ProfilePhotoImageProviderFactory.shared

        // The timeline waits on the partner's photo, so both objects are made
        // here and the timeline reads the photo's loading state through a closure.
        let partnerPhoto = PairingProfilePhoto()
        _partnerPhoto = State(initialValue: partnerPhoto)
        _timeline = State(
            initialValue: PairingCelebrationTimeline(isPartnerPhotoLoading: { partnerPhoto.isLoading })
        )
    }

    private var currentName: String {
        currentDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationYouName)
    }

    private var partnerName: String {
        partnerDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationPartnerName)
    }

    private var hasPartnerName: Bool {
        partnerDisplayName?.trimmedNonEmpty != nil
    }

    private var stacksNames: Bool {
        dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    private var canShowIntro: Bool {
        scenePhase == .active && launchContentRevealed && !AppLockModel.shared.isCovering
    }

    var body: some View {
        // The gesture that skips the intro ends above Continue. Give the button
        // its final space from the first frame, including while it fades in.
        VStack(spacing: PaeoniaSpacing.space16) {
            GeometryReader { proxy in
                let heartCenter = CGPoint(
                    x: proxy.size.width / 2,
                    y: proxy.size.height * PairingCelebrationTiming.centerYRatio
                )
                let slotTarget = partnerSlot == .zero
                    ? heartCenter
                    : CGPoint(x: partnerSlot.midX, y: partnerSlot.midY)

                stage(heartCenter: heartCenter, slotTarget: slotTarget)
                    .coordinateSpace(.named(Self.coordinateSpace))
            }

            dismissButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: canShowIntro, initial: true) { _, visible in
            guard visible else {
                stopCelebration()
                return
            }
            timeline.begin(
                playsIntro: playsIntro,
                reduceMotion: reduceMotion,
                partnerNameKnown: hasPartnerName,
                onIntroComplete: onIntroComplete
            )
        }
        .onChange(of: partnerDisplayName?.trimmedNonEmpty) { _, name in
            if name != nil {
                timeline.partnerNameDidArrive()
            }
        }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled { timeline.finishWithoutMotion() }
        }
        .onChange(of: timeline.phase) { _, phase in
            // The petals fire as the partner's avatar reaches its place. A skipped intro
            // never passes through `linking`, so it gets no shower.
            if phase == .linking {
                petalShower(seed: "pairing", hearts: true, after: Self.landingTime)
            }
        }
        .onChange(of: timeline.isSettled) { _, isSettled in
            if isSettled {
                AccessibilityNotification.Announcement(connectedText).post()
            }
        }
        .task(id: currentProfilePhotoAssetID) {
            await currentPhoto.load(assetID: currentProfilePhotoAssetID, provider: profilePhotoProvider)
        }
        .task(id: partnerProfilePhotoAssetID) {
            await partnerPhoto.load(assetID: partnerProfilePhotoAssetID, provider: profilePhotoProvider)
        }
        .onDisappear(perform: stopCelebration)
    }

    private func stopCelebration() {
        petalShower.cancel(seed: "pairing")
        timeline.stop()
    }

    private var connectedText: String {
        isReunion
            ? String(localized: .pairingCelebrationReunionAnnouncement(partnerName))
            : String(localized: .pairingCelebrationConnectedAnnouncement(partnerName))
    }

    /// Everything except the button. VoiceOver reads it as one element, and a tap
    /// on it ends the intro early.
    private func stage(heartCenter: CGPoint, slotTarget: CGPoint) -> some View {
        // The button trait applies only while a tap still does something, which
        // the rule cannot see.
        // swiftlint:disable:next accessibility_trait_for_button
        ZStack {
            core

            PairingCelebrationProfilesView(
                currentName: currentName,
                currentPhoto: currentPhoto.image,
                partnerName: partnerName,
                partnerPhoto: partnerPhoto.image,
                partnerSlotIsPlaceholder: timeline.mode != .settled,
                surroundingsOpacity: timeline.surroundingsShown ? 1 : 0,
                slotCoordinateSpace: Self.coordinateSpace,
                stacksNames: stacksNames,
                onPartnerSlotChange: { partnerSlot = $0 }
            )

            partnerHero(heartCenter: heartCenter, slotTarget: slotTarget)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded { skipIntro() }, isEnabled: timeline.canSkip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(connectedText))
        .accessibilityIdentifier(timeline.showsParticles ? "pairingCelebration.intro" : "pairingCelebration.connection")
        .accessibilityAddTraits(timeline.canSkip ? .isButton : [])
        .accessibilityActions {
            if timeline.canSkip {
                Button {
                    skipIntro()
                } label: {
                    Text(.pairingCelebrationSkipAnimationAction)
                }
            }
        }
    }

    @ViewBuilder
    private var core: some View {
        if timeline.showsHeart {
            PairingCelebrationParticleField(
                playback: timeline.particlePlayback,
                showsParticles: timeline.showsParticles
            )
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func partnerHero(heartCenter: CGPoint, slotTarget: CGPoint) -> some View {
        if timeline.mode == .playing && timeline.partnerRevealed {
            let metrics = PairingCelebrationProfilesView.Metrics.celebration
            PairingCelebrationLandingConnector(
                heartCenter: CGPoint(x: heartCenter.x, y: slotTarget.y),
                avatarCenter: timeline.partnerLanded ? slotTarget : heartCenter,
                avatarScale: timeline.partnerScale,
                heartRadius: metrics.connectorCircleDiameter / 2,
                avatarRadius: metrics.avatarDiameter / 2
            )
            .stroke(
                PaeoniaPalette.petalLight.paeoniaShade(.strong),
                lineWidth: metrics.connectorLineThickness
            )
            .opacity(timeline.surroundingsShown ? 1 : 0)
            .accessibilityHidden(true)

            PairingCelebrationAvatar(
                name: partnerName,
                tint: .paeoniaPartner,
                image: partnerPhoto.image
            )
            .scaleEffect(timeline.partnerScale)
            .shadow(color: Color.paeoniaPartner.paeoniaShade(.strong), radius: timeline.partnerGlow)
            .opacity(timeline.partnerOpacity)
            .position(timeline.partnerLanded ? slotTarget : heartCenter)
            .accessibilityHidden(true)
        }
    }

    private var dismissButton: some View {
        let isVisible = timeline.dismissButtonShown

        return Button(action: dismiss) {
            Text(dismissTitle)
                .contentTransition(.opacity)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .accessibilityIdentifier("pairingCelebration.continue")
        // The gift can finish loading after the button is up.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: String(localized: dismissTitle))
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .disabled(!isVisible)
        .accessibilityHidden(true, isEnabled: !isVisible)
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .layoutPriority(1)
    }

    private func skipIntro() {
        guard timeline.canSkip else { return }
        petalShower.cancel(seed: "pairing")
        timeline.skip()
    }

    private func dismiss() {
        petalShower.cancel(seed: "pairing")
        PaeoniaHaptics.pairingCelebrationDismissed()
        onDismiss()
    }
}

#Preview("Intro") {
    PairingCelebrationView(
        currentDisplayName: "Hjalmar Karlsen",
        partnerDisplayName: "Oda Larsen",
        playsIntro: true
    )
    .contentMargins(for: .container, edges: .horizontal)
    .padding(.top, PaeoniaSpacing.screenTopSpacing)
    .padding(.bottom, PaeoniaSpacing.space16)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}

#Preview("Settled") {
    PairingCelebrationView(
        currentDisplayName: "Hjalmar Karlsen",
        partnerDisplayName: "Oda Larsen",
        playsIntro: false
    )
    .contentMargins(for: .container, edges: .horizontal)
    .padding(.top, PaeoniaSpacing.screenTopSpacing)
    .padding(.bottom, PaeoniaSpacing.space16)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
