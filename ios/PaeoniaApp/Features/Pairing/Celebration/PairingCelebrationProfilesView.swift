import SwiftUI
import UIKit

/// A circular avatar showing a person's profile photo, falling back to initials.
/// Used both in the linked row and as the hero avatar that bursts from the heart
/// and flies into place. The fixed diameter is scaled up via `scaleEffect` when
/// shown large, so the whole avatar scales cleanly.
struct PairingCelebrationAvatar: View {
    /// The diameter used by the pairing celebration, where the flying hero avatar
    /// must land exactly over the settled slot. Also the default for callers that
    /// don't need a smaller avatar.
    static let diameter: CGFloat = 84

    let name: String
    let tint: Color
    /// The decoded photo. Callers decode once, never in a view body.
    let image: UIImage?
    let diameter: CGFloat

    init(
        name: String,
        tint: Color,
        image: UIImage? = nil,
        diameter: CGFloat = PairingCelebrationAvatar.diameter
    ) {
        self.name = name
        self.tint = tint
        self.image = image
        self.diameter = diameter
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.paeoniaShade(.subtle))

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
            } else {
                initials
            }

            Circle()
                .strokeBorder(tint.paeoniaShade(.dense), lineWidth: 1.5)
        }
        .frame(width: diameter, height: diameter)
        // Every screen that shows this avatar describes both people as one element.
        .accessibilityHidden(true)
    }

    private var initials: some View {
        Text(PaeoniaProfilePhotoAvatar.initials(for: name))
            .font(.system(size: diameter * 0.33, weight: .semibold, design: .rounded))
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// The final, settled state: the two people with a connecting line between their
/// avatars and a heart centered on that line. The line aligns to the vertical
/// center of both avatar circles via a custom alignment guide.
///
/// During the intro the partner's avatar flies in from the center, so the partner
/// slot is left as a space-reserving placeholder that publishes its frame (the
/// flying avatar then lands exactly over it). Its overlay draws the right-hand
/// line during landing. The remaining row fades in through `surroundingsOpacity`.
struct PairingCelebrationProfilesView: View {
    /// Sizing for the settled layout. The celebration preset must stay identical to
    /// the original layout so the flying avatar still lands exactly over its
    /// settled slot.
    struct Metrics {
        var avatarDiameter: CGFloat
        var columnWidth: CGFloat
        var connectorWidth: CGFloat
        var avatarNameSpacing: CGFloat
        var nameFont: Font
        var connectorCircleDiameter: CGFloat
        var heartFontSize: CGFloat
        var connectorLineThickness: CGFloat
        var connectorRingWidth: CGFloat

        static let celebration = Metrics(
            avatarDiameter: 84,
            columnWidth: 112,
            connectorWidth: 82,
            avatarNameSpacing: PaeoniaSpacing.space12,
            nameFont: PaeoniaTypography.bodyEmphasis,
            connectorCircleDiameter: 34,
            heartFontSize: 13,
            connectorLineThickness: 1.5,
            connectorRingWidth: 1.2
        )
    }

    let currentName: String
    let currentPhoto: UIImage?
    let partnerName: String
    let partnerPhoto: UIImage?
    /// When true the partner slot is an invisible placeholder and the partner
    /// avatar is drawn as a flying overlay above this view; when false the avatar
    /// is drawn in place (used when the intro is skipped).
    let partnerSlotIsPlaceholder: Bool
    let surroundingsOpacity: Double
    let slotCoordinateSpace: String
    let stacksNames: Bool
    /// The portraits and the heart are on their way to Us (`UsArrival`), so only the names are left.
    var isLeaving = false
    var onHeartMove: (CGPoint) -> Void = { _ in }
    var metrics: Metrics = .celebration
    let onPartnerSlotChange: (CGRect) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heartbeatScale: CGFloat = 1

    /// The line must touch both avatar perimeters, so it spans the full
    /// center-to-center distance (one column plus the connector) minus both radii.
    private var connectorLineWidth: CGFloat {
        metrics.columnWidth + metrics.connectorWidth - metrics.avatarDiameter
    }

    var body: some View {
        VStack(spacing: metrics.avatarNameSpacing) {
            linkedRow
            if stacksNames {
                // Only the names scroll. The flying avatar stays over its slot.
                ViewThatFits(in: .vertical) {
                    names.fixedSize(horizontal: false, vertical: true)
                    ScrollView { names }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                }
                .opacity(surroundingsOpacity)
                .modifier(LeavingName(isLeaving: isLeaving))
            }
        }
        .frame(maxWidth: .infinity)
        .onPreferenceChange(PartnerSlotPreferenceKey.self) { onPartnerSlotChange($0) }
    }

    private var names: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(currentName)
            Text(partnerName)
        }
        .font(metrics.nameFont)
        .foregroundStyle(.paeoniaTextPrimary)
        .multilineTextAlignment(.center)
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
    }

    private var linkedRow: some View {
        HStack(alignment: .avatarCenter, spacing: 0) {
            column(name: currentName) {
                PairingCelebrationAvatar(
                    name: currentName,
                    tint: .paeoniaMe,
                    image: currentPhoto,
                    diameter: metrics.avatarDiameter
                )
                    .alignmentGuide(.avatarCenter) { _ in metrics.avatarDiameter / 2 }
            }
            .opacity(surroundingsOpacity)

            connector
                .opacity(surroundingsOpacity)
                .opacity(isLeaving ? 0 : 1)
                .onGeometryChange(for: CGPoint.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { onHeartMove($0) }

            column(name: partnerName, nameOpacity: surroundingsOpacity) {
                partnerSlot
                    .alignmentGuide(.avatarCenter) { _ in metrics.avatarDiameter / 2 }
            }
        }
    }

    private func column<Avatar: View>(
        name: String,
        nameOpacity: Double = 1,
        @ViewBuilder avatar: () -> Avatar
    ) -> some View {
        VStack(spacing: metrics.avatarNameSpacing) {
            avatar()
                .opacity(isLeaving ? 0 : 1)

            if !stacksNames {
                Text(name)
                    .font(metrics.nameFont)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(nameOpacity)
                    .modifier(LeavingName(isLeaving: isLeaving))
            }
        }
        .frame(width: metrics.columnWidth)
    }

    @ViewBuilder
    private var partnerSlot: some View {
        if partnerSlotIsPlaceholder {
            // Reserve the avatar's space and publish where it sits so the flying
            // avatar can land exactly here.
            Color.clear
                .frame(width: metrics.avatarDiameter, height: metrics.avatarDiameter)
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: PartnerSlotPreferenceKey.self,
                            value: geometry.frame(in: .named(slotCoordinateSpace))
                        )
                    }
                )
        } else {
            PairingCelebrationAvatar(
                name: partnerName,
                tint: .paeoniaPartner,
                image: partnerPhoto,
                diameter: metrics.avatarDiameter
            )
        }
    }

    private var connector: some View {
        ZStack {
            // The line overflows the connector frame on both sides so it reaches
            // all the way to the avatar circles while leaving column spacing intact.
            HStack(spacing: 0) {
                Rectangle()
                Rectangle()
                    .opacity(partnerSlotIsPlaceholder ? 0 : 1)
            }
            .foregroundStyle(PaeoniaPalette.petalLight.paeoniaShade(.strong))
            .frame(width: connectorLineWidth, height: metrics.connectorLineThickness)

            Circle()
                .fill(.paeoniaBackgroundPrimary)
                .frame(width: metrics.connectorCircleDiameter, height: metrics.connectorCircleDiameter)

            Circle()
                .stroke(PaeoniaPalette.petalLight.paeoniaShade(.dense), lineWidth: metrics.connectorRingWidth)
                .frame(width: metrics.connectorCircleDiameter, height: metrics.connectorCircleDiameter)

            beatingHeart
        }
        .frame(width: metrics.connectorWidth, height: metrics.connectorCircleDiameter)
        .accessibilityHidden(true)
    }

    /// Always the same single image so its identity stays stable: the connector
    /// fades in during the settle spring, and any structural swap here would make
    /// SwiftUI animate the heart in from the container origin. The lub-dub pulse is
    /// driven purely by `heartbeatScale`, which scales around center without moving.
    private var beatingHeart: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: metrics.heartFontSize, weight: .semibold))
            .foregroundStyle(PaeoniaPalette.petalLight)
            .accessibilityHidden(true)
            .scaleEffect(reduceMotion ? 1 : heartbeatScale)
            .task(id: reduceMotion) {
                guard !reduceMotion else {
                    heartbeatScale = 1
                    return
                }
                await runHeartbeat()
            }
    }

    /// Beats twice (a strong lub, a softer dub) and then rests, on a loop, so the
    /// link reads like a calm resting heart rather than a steady fast pulse.
    @MainActor
    private func runHeartbeat() async {
        do {
            while !Task.isCancelled {
                withAnimation(PaeoniaMotion.easeOut(duration: 0.14)) { heartbeatScale = 1.22 }
                try await Task.sleep(for: .seconds(0.15))

                withAnimation(.easeIn(duration: 0.16)) { heartbeatScale = 1 }
                try await Task.sleep(for: .seconds(0.12))

                withAnimation(PaeoniaMotion.easeOut(duration: 0.12)) { heartbeatScale = 1.12 }
                try await Task.sleep(for: .seconds(0.12))

                withAnimation(.easeIn(duration: 0.2)) { heartbeatScale = 1 }
                try await Task.sleep(for: .seconds(0.95))
            }
        } catch {
            // Cancellation ends the current beat as well as the loop.
            return
        }
    }
}

private struct LeavingName: ViewModifier {
    let isLeaving: Bool

    func body(content: Content) -> some View {
        content.animation(PaeoniaMotion.buttonPress) { $0.opacity(isLeaving ? 0 : 1) }
    }
}

private struct PartnerSlotPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

private extension VerticalAlignment {
    /// Aligns the connecting line and heart to the vertical center of the avatar
    /// circles, independent of the name labels beneath them.
    enum AvatarCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }

    static let avatarCenter = VerticalAlignment(AvatarCenter.self)
}
