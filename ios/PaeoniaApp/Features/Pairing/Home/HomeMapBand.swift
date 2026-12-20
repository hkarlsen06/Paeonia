import SwiftUI

extension HomeMapLayout {
    /// Every layer uses the same moving bounds, including the clearance needed
    /// for the titles, notes, decorations and last-seen labels.
    func band<Layer: View>(
        _ couple: HomeMapCouple?, _ screen: HomeMapScreen,
        @ViewBuilder content: @escaping (HomeMapMetrics) -> Layer
    ) -> some View {
        GeometryReader { geometry in
            HomeMapBand(
                height: geometry.size.height, screen: screen, markers: markerMeasurements,
                avatarSize: avatarSize, isNear: couple?.isNear ?? true, content: content
            )
        }
    }
}

private struct HomeMapBand<Content: View>: View, Animatable {
    var height: CGFloat
    var screen: HomeMapScreen
    var markers: StoryMarkerMeasurements
    let avatarSize: CGFloat
    let isNear: Bool
    var content: (HomeMapMetrics) -> Content

    typealias Pair = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<Pair, AnimatablePair<Pair, CGFloat>> {
        get {
            AnimatablePair(
                Pair(height, screen.additionalHeaderHeight),
                AnimatablePair(Pair(markers.above, markers.below), markers.halfWidth)
            )
        }
        set {
            height = newValue.first.first
            screen.additionalHeaderHeight = newValue.first.second
            markers.above = newValue.second.first.first
            markers.below = newValue.second.first.second
            markers.halfWidth = newValue.second.second
        }
    }

    var body: some View {
        let metrics = HomeMapMetrics(
            screen: screen, bandHeight: max(height, screen.shortestBand(for: markers)),
            avatarSize: avatarSize, isNear: isNear, markerMeasurements: markers
        )
        content(metrics)
            // Positions already follow the interpolated bounds and camera.
            .transaction { $0.animation = nil }
    }
}
