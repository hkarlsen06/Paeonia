import SwiftUI

/// How the map fades into the cards, and the light over it.
extension HomeMapLayout {
    @ViewBuilder
    func mapMask(_ couple: HomeMapCouple?, _ metrics: HomeMapMetrics) -> some View {
        let screen = metrics.screen
        if screen.cardsColumnEnd != nil {
            // The cards lie over the map, so it runs to the screen's edges.
            Color.black
        } else if couple == nil {
            // Without the couple, the world fades out above the cards.
            fadeMask(bottom: cardsTop + screen.mapBleed.height, fadeLength: cardsTop * 0.6)
                .overlay(alignment: .top) { pulledTopFade(bleed: screen.mapBleed.height) }
                .compositingGroup()
        } else {
            fadeMask(bottom: metrics.bandHeight + screen.mapBleed.height, fadeLength: metrics.fadeLength)
        }
    }

    /// Eases out over a long stretch, so the map runs into the cards instead of ending.
    func fadeMask(bottom: CGFloat, fadeLength: CGFloat) -> some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.75), location: 0.15),
                    .init(color: .black.opacity(0.45), location: 0.35),
                    .init(color: .black.opacity(0.2), location: 0.6),
                    .init(color: .black.opacity(0.06), location: 0.82),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: max(fadeLength, 0))
        }
        .frame(height: max(bottom, 0))
    }

    /// The world moves down with a pull, so its top edge fades out instead of ending in a line. At rest
    /// the fade lies in the part above the screen. It grows with the pull, softer the more of it shows.
    private func pulledTopFade(bleed: CGFloat) -> some View {
        let longest: CGFloat = 200
        return LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(0.94), location: 0.18),
                .init(color: .black.opacity(0.8), location: 0.4),
                .init(color: .black.opacity(0.55), location: 0.65),
                .init(color: .black.opacity(0.25), location: 0.85),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: longest)
        .visualEffect { content, proxy in
            // The frame starts `bleed` above the page, so this is how far the page is pulled down.
            let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY + bleed)
            return content.scaleEffect(y: min(longest, bleed + pull) / longest, anchor: .top)
        }
        .blendMode(.destinationOut)
    }

    /// The other tabs' light from the top, drawn over the map so Home has it too. The map is
    /// darker than the plain background, so the light is stronger here to look the same. It
    /// stays put while the map scrolls away, like the light behind the cards. It covers the
    /// whole map view, past the screen's edges, so its frame grows by one scale both ways and
    /// its glows stay on the screen's top corners at their usual size.
    func tabLight(_ screen: HomeMapScreen) -> some View {
        let bleed = screen.mapBleed
        let height = (screen.visibleBottom + screen.bottomInset) * PaeoniaTabLight.reach
        let scale = screen.mapViewSize.width / screen.fullWidth
        let frame = CGSize(width: screen.mapViewSize.width, height: height * scale)
        let leadingEdge = bleed.width - screen.leadingInset
        return PaeoniaTabLight(
            strength: 0.35,
            leadingCorner: UnitPoint(x: leadingEdge / frame.width, y: bleed.height / frame.height),
            trailingCorner: UnitPoint(
                x: (leadingEdge + screen.fullWidth) / frame.width, y: bleed.height / frame.height
            ),
            radiusFraction: screen.fullWidth / frame.width
        )
        .frame(width: frame.width, height: frame.height)
        .visualEffect { content, proxy in
            content.offset(y: max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY - bleed.height))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
