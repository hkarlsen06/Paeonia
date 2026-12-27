import SwiftUI

/// Where each card sits on the hub's page, and the card the open game came from. It is a plain
/// class so scrolling does not redraw the hub.
@MainActor
final class GamesHubCardPlaces {
    nonisolated static let page = "games.hub.page"

    nonisolated struct Reading: Equatable {
        var offset: CGFloat = 0
        var height: CGFloat = 0

        init() {}

        init(_ geometry: ScrollGeometry) {
            offset = geometry.contentOffset.y + geometry.contentInsets.top
            height = geometry.containerSize.height
        }
    }

    var reading = Reading()
    private var places: [GameKind: CGRect] = [:]
    private var opened: Opened?

    private struct Opened {
        let kind: GameKind
        /// Where the card was on the page and on screen.
        let pageTop: CGFloat
        let screenTop: CGFloat
    }

    func place(_ kind: GameKind, at frame: CGRect) {
        places[kind] = frame
    }

    func open(_ kind: GameKind) {
        opened = places[kind].map {
            Opened(kind: kind, pageTop: $0.minY, screenTop: $0.minY - reading.offset)
        }
    }

    func forgetOpened() {
        opened = nil
    }

    /// The offset that shows the opened card where it was on screen, or nil while it hasn't moved on
    /// the page. The hub then stays as it was left.
    func offsetAfterMove() -> CGFloat? {
        guard let opened, let place = places[opened.kind], abs(place.minY - opened.pageTop) > 1 else { return nil }
        let screenTop = min(max(opened.screenTop, 0), max(0, reading.height - place.height))
        return max(0, place.minY - screenTop)
    }
}
