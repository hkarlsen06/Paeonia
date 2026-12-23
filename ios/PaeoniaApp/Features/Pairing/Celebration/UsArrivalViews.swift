import SwiftUI

/// The plum over Us. It opens inside the ring first, then outward from the card to the edges
/// of the screen, so the things to try come first and the tab bar last.
struct UsArrivalCover: View {
    let arrival: UsArrival
    let link: UsArrival.Link

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageTakesTouches = false

    private static let feather: CGFloat = 44

    var body: some View {
        GeometryReader { proxy in
            let window = proxy.frame(in: .global)
            let ring = arrival.ringFrame(link, in: window)
            Color.paeoniaBackgroundPrimary
                .mask {
                    if !reduceMotion, let card = arrival.cardFrame {
                        opening(
                            ring: ring, card: card.offsetBy(dx: -window.minX, dy: -window.minY),
                            page: CGRect(origin: .zero, size: window.size)
                        )
                    } else {
                        Rectangle()
                    }
                }
                .opacity(arrival.isOpen && !arrival.opensOntoCard ? 0 : 1)
                .animation(PaeoniaMotion.stateChange, value: arrival.isOpen)
                .allowsHitTesting(false)
            // Nothing can be seen there yet, so a second tap on Continue must not pick a tab.
            Color.clear
                .contentShape(TouchShield(opening: arrival.isOpen ? ring : nil), eoFill: true)
                .onTapGesture {}
                .allowsHitTesting(!pageTakesTouches && !arrival.isInterrupted)
        }
        .animation(PaeoniaMotion.buttonPress) { $0.opacity(arrival.isInterrupted ? 0 : 1) }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: arrival.isOpen) {
            guard arrival.isOpen else { return }
            try? await Task.sleep(for: arrival.pageVisible)
            pageTakesTouches = true
        }
    }

    private func opening(ring: CGRect, card: CGRect, page: CGRect) -> some View {
        let isOpen = arrival.isOpen
        let light = isOpen ? page.insetBy(dx: -3 * Self.feather, dy: -3 * Self.feather) : card
        return ZStack {
            Rectangle()
            RoundedRectangle(cornerRadius: arrival.ringRadius, style: .continuous)
                .frame(width: ring.width, height: ring.height)
                .position(x: ring.midX, y: ring.midY)
                .animation(UsArrival.opening, value: isOpen)
                .opacity(isOpen ? 1 : 0)
                .animation(PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionSlow), value: isOpen)
                .blendMode(.destinationOut)
            RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                .frame(width: light.width, height: light.height)
                .position(x: light.midX, y: light.midY)
                .blur(radius: Self.feather)
                .animation(UsArrival.page, value: isOpen)
                .opacity(isOpen ? 1 : 0)
                .animation(
                    PaeoniaMotion.easeOut(duration: UsArrival.pageDuration).delay(UsArrival.pageDelay), value: isOpen
                )
                .blendMode(.destinationOut)
        }
        .compositingGroup()
    }
}

/// The portraits, the heart and its ring, over the celebration as it leaves and Us as it opens.
struct UsArrivalLink: View {
    let arrival: UsArrival
    let link: UsArrival.Link

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasGathered = false

    private typealias Metrics = PairingCelebrationProfilesView.Metrics

    var body: some View {
        GeometryReader { proxy in
            let window = proxy.frame(in: .global)
            let ring = arrival.ringFrame(link, in: window)
            let center = CGPoint(x: link.center.x - window.minX, y: link.center.y - window.minY)
            ZStack {
                UsArrivalPortraits(link: link, gathered: hasGathered ? 1 : 0)
                    .position(center)
                    .opacity(arrival.opensOntoCard ? 0 : 1)
                    .animation(PaeoniaMotion.stateChange, value: arrival.opensOntoCard)
                RoundedRectangle(cornerRadius: arrival.ringRadius, style: .continuous)
                    .strokeBorder(
                        Color.paeoniaAccentPrimary,
                        lineWidth: arrival.opensOntoCard
                            ? PaeoniaRadius.strokeEmphasis : Metrics.celebration.connectorRingWidth
                    )
                    .frame(width: ring.width, height: ring.height)
                    .position(x: ring.midX, y: ring.midY)
                    .animation(UsArrival.opening, value: arrival.isOpen)
                UsArrivalHeart(isBeating: !reduceMotion)
                    .scaleEffect(arrival.opensOntoCard ? 1.9 : 1)
                    .opacity(arrival.opensOntoCard ? 0 : 1)
                    .animation(PaeoniaMotion.stateChange, value: arrival.isOpen)
                    .position(center)
            }
            .opacity(arrival.isOpen && !arrival.opensOntoCard ? 0 : 1)
            .animation(PaeoniaMotion.stateChange, value: arrival.isOpen)
        }
        .animation(PaeoniaMotion.buttonPress) { $0.opacity(arrival.isInterrupted ? 0 : 1) }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .background {
            // The page is in its final place. A finger on it ends the decoration.
            if arrival.isOpen {
                PaeoniaWindowTouches { down in
                    if down { arrival.interrupt() }
                }
                .allowsHitTesting(false)
            }
        }
        .task(id: arrival.isInterrupted) {
            guard arrival.isInterrupted else { return }
            try? await Task.sleep(for: .seconds(PaeoniaMotion.motionFast))
            arrival.finish()
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(UsArrival.gather) { hasGathered = true }
        }
    }
}

/// Both portraits on their line, drawn in toward the heart until they fit behind it.
private struct UsArrivalPortraits: View, Animatable {
    let link: UsArrival.Link
    var gathered: CGFloat

    var animatableData: CGFloat {
        get { gathered }
        set { gathered = newValue }
    }

    var body: some View {
        let metrics = PairingCelebrationProfilesView.Metrics.celebration
        let tucked = (metrics.connectorCircleDiameter - 6) / metrics.avatarDiameter
        let scale = 1 - gathered * (1 - tucked)
        let distance = (metrics.columnWidth + metrics.connectorWidth) / 2 * (1 - gathered)
        // The row keeps the reading order, so the portraits start where the celebration had them.
        HStack(spacing: 0) {
            Color.clear.frame(width: 1).overlay {
                portrait(link.currentName, .paeoniaMe, link.currentPhoto).scaleEffect(scale)
            }
            Color.clear.frame(width: max(0, 2 * distance - 1))
            Color.clear.frame(width: 1).overlay {
                portrait(link.partnerName, .paeoniaPartner, link.partnerPhoto)
                    .shadow(color: Color.paeoniaPartner.paeoniaShade(.strong), radius: link.partnerGlow)
                    .scaleEffect(scale)
            }
        }
        .frame(height: 1)
        .background {
            Rectangle()
                .fill(PaeoniaPalette.petalLight.paeoniaShade(.strong))
                .frame(
                    width: max(0, 2 * distance - metrics.avatarDiameter * scale), height: metrics.connectorLineThickness
                )
        }
        .overlay {
            Circle()
                .fill(.paeoniaBackgroundPrimary)
                .frame(width: metrics.connectorCircleDiameter, height: metrics.connectorCircleDiameter)
        }
    }

    private func portrait(_ name: String, _ tint: Color, _ image: UIImage?) -> some View {
        PairingCelebrationAvatar(name: name, tint: tint, image: image)
            .fixedSize()
    }
}

/// The celebration's resting heart. It keeps beating for as long as Us takes.
private struct UsArrivalHeart: View {
    let isBeating: Bool

    var body: some View {
        let heart = Image(systemName: "heart.fill")
            .font(.system(size: PairingCelebrationProfilesView.Metrics.celebration.heartFontSize, weight: .semibold))
            .foregroundStyle(PaeoniaPalette.petalLight)
            .accessibilityHidden(true)
        if isBeating {
            heart.keyframeAnimator(initialValue: 1.0, repeating: true) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                CubicKeyframe(1.22, duration: 0.15)
                CubicKeyframe(1, duration: 0.17)
                CubicKeyframe(1.12, duration: 0.12)
                CubicKeyframe(1, duration: 0.2)
                LinearKeyframe(1, duration: 0.95)
            }
        } else {
            heart
        }
    }
}

private struct TouchShield: Shape {
    let opening: CGRect?

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let opening { path.addRect(opening) }
        return path
    }
}

private extension UsArrival {
    /// The heart's ring, or the card it opens onto, in a view that fills `window`.
    func ringFrame(_ link: Link, in window: CGRect) -> CGRect {
        let diameter = PairingCelebrationProfilesView.Metrics.celebration.connectorCircleDiameter
        let ring = CGRect(
            x: link.center.x - diameter / 2, y: link.center.y - diameter / 2, width: diameter, height: diameter
        )
        return (opensOntoCard ? cardFrame ?? ring : ring).offsetBy(dx: -window.minX, dy: -window.minY)
    }

    var ringRadius: CGFloat {
        opensOntoCard
            ? PaeoniaRadius.standard : PairingCelebrationProfilesView.Metrics.celebration.connectorCircleDiameter / 2
    }
}
