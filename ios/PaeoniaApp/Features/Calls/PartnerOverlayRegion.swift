import SwiftUI
import UIKit

/// Fixed parts of the front screen. A message, list row or other scrolling item should
/// never move the partner as it passes underneath.
package nonisolated enum PartnerOverlayRegion {
    case writing, controls, avoid, playfield, column, tools, openSpace
    case playerPortrait, boardHeader, boardSideHeader, boardVideo, toolbarAvatar
    /// The toolbar's place in a screen that slides in over the front one, measured where it comes to rest.
    case slidingToolbarAvatar
    /// The partner's own picture on this screen, which the avatar stands in for from either side.
    case partnerPicture
    /// What a bar has in the middle instead of a title, such as a game's score. Only a notice keeps clear of it.
    case title
    /// Buttons that belong together in a top row the screen draws itself. A notice covers all of them or none.
    case barButtons
    /// Buttons in a tab's corners. They are kept clear of like `avoid`, but where the person puts the
    /// avatar there counts for the other tabs too, as when it is moved from side to side in a toolbar.
    case cornerButtons
    /// The way out of what the person is doing, such as Done while drawing. No notice ever covers it.
    case finishButton
    /// Comes and goes over any screen, so it is something to keep clear of and never the screen itself.
    case banner
}

/// What draws the partner's avatar over the app's screens. A screen tells it which parts to keep clear of,
/// and leaves a place for the avatar in its toolbar.
package protocol PartnerOverlayHost: AnyObject {
    var regions: any PartnerRegionTracking { get }
    /// The side of the toolbar the avatar stands on, or nil while it isn't there.
    var toolbarAvatarEdge: HorizontalEdge? { get }
    var toolbarAvatarPlace: AnyView { get }
}

/// Keeps the marks that `partnerOverlayRegion` makes.
package protocol PartnerRegionTracking: AnyObject {
    func report(id: ObjectIdentifier, region: PartnerOverlayRegion, frame: CGRect, from view: UIView)
    func leaveWindow(_ id: ObjectIdentifier)
    func remove(_ id: ObjectIdentifier)
}

extension EnvironmentValues {
    @Entry package var partnerOverlayTabIsActive = true
    @Entry package var partnerOverlayContentScrolls = false
    /// The screen is moving under a finger or on its way in, so its marks keep the places they had at rest.
    @Entry package var partnerOverlayMarksHold = false
    /// The screen is growing into place. Its marks are measured in this named space, which lies where the
    /// window will be, so they say from the start where everything comes to rest.
    @Entry package var partnerOverlayRestSpace: String?
    /// Set by the app while someone is signed in.
    @Entry package var partnerOverlayHost: (any PartnerOverlayHost)?
}

extension View {
    package func partnerOverlayRegion(_ region: PartnerOverlayRegion, isActive: Bool = true) -> some View {
        background {
            if isActive { PartnerRegionReader(region: region) }
        }
    }

    /// A sheet without a navigation bar has nothing in its top corner, so the partner's avatar can stay
    /// there, where a bar's button would be.
    package func partnerAvatarCorner(isEmpty: Bool = true) -> some View {
        overlay(alignment: .topTrailing) {
            Color.clear
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .partnerOverlayRegion(.toolbarAvatar, isActive: isEmpty)
                .padding(PaeoniaSpacing.space16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PartnerRegionReader: View {
    let region: PartnerOverlayRegion

    @Environment(\.partnerOverlayHost) private var host
    @Environment(\.partnerOverlayTabIsActive) private var active
    @Environment(\.partnerOverlayContentScrolls) private var scrolls
    @Environment(\.partnerOverlayMarksHold) private var holds
    @Environment(\.partnerOverlayRestSpace) private var restSpace

    var body: some View {
        if let host, active, !scrolls {
            GeometryReader { proxy in
                PartnerRegionMarker(
                    scene: host.regions, region: region, size: proxy.size, frame: proxy.frame(in: .global),
                    restFrame: restSpace.map { proxy.frame(in: .named($0)) }, holds: holds)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Preferences stop at a sheet, and SwiftUI's global space starts over there.
/// Identify the presentation that owns the marker and measure in the app window.
private struct PartnerRegionMarker: UIViewRepresentable {
    let scene: any PartnerRegionTracking
    let region: PartnerOverlayRegion
    /// The mark's own size, which a screen that shows smaller for a while doesn't change.
    let size: CGSize
    /// Changes when the mark moves, so the marker measures again.
    let frame: CGRect
    let restFrame: CGRect?
    let holds: Bool

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.scene = scene
        marker.region = region
        marker.measuredSize = size
        marker.restFrame = restFrame
        marker.holds = holds
        marker.report()
    }

    static func dismantleUIView(_ marker: Marker, coordinator: ()) {
        marker.removeRegion()
    }

    final class Marker: UIView {
        weak var scene: (any PartnerRegionTracking)?
        // Only the origin needs a view. A full-size UIKit view can obscure the controls
        // it measures from accessibility hit testing even with interaction disabled.
        var measuredSize = CGSize.zero
        var restFrame: CGRect?
        var region = PartnerOverlayRegion.avoid
        var holds = false
        private var pending = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                guard !holds else { return }
                let rect = CGRect(origin: .zero, size: measuredSize)
                guard let window else { return leaveWindow() }
                guard !rect.isEmpty else { return removeRegion() }
                let place = restFrame ?? place(of: rect, in: window)
                scene?.report(id: ObjectIdentifier(self), region: region, frame: place, from: self)
            }
        }

        /// Where the mark comes to rest in the window: once its screen has slid in, and at the full size of
        /// a game that shows smaller over its chat (`GameChatShrink`).
        private func place(of rect: CGRect, in window: UIWindow) -> CGRect {
            let navigation = sequence(first: self as UIResponder, next: \.next)
                .lazy.compactMap { $0 as? UINavigationController }.first
            guard let screen = navigation?.view, let host = screen.superview else { return convert(rect, to: window) }
            if region == .slidingToolbarAvatar { return convert(rect, to: screen) }
            guard !CATransform3DIsIdentity(host.layer.sublayerTransform) else { return convert(rect, to: window) }
            let inHost = convert(rect, to: screen).offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
            return host.convert(inHost, to: window)
        }

        private func leaveWindow() {
            scene?.leaveWindow(ObjectIdentifier(self))
        }

        func removeRegion() {
            let id = ObjectIdentifier(self)
            DispatchQueue.main.async { [weak scene] in scene?.remove(id) }
        }
    }
}
