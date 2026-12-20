import SwiftUI
import UIKit

/// Fixed parts of the front screen. A message, list row or other scrolling item should
/// never move the partner as it passes underneath.
nonisolated enum PartnerOverlayRegion {
    case writing, controls, avoid, playfield, column, tools, openSpace
    case playerPortrait, boardHeader, boardSideHeader, boardVideo, toolbarAvatar
}

extension EnvironmentValues {
    @Entry var partnerOverlayTabIsActive = true
}

extension View {
    func partnerOverlayRegion(_ region: PartnerOverlayRegion, isActive: Bool = true) -> some View {
        background {
            if isActive { PartnerRegionReader(region: region) }
        }
    }
}

private struct PartnerRegionReader: View {
    let region: PartnerOverlayRegion

    @Environment(\.callBubbleSource) private var model
    @Environment(\.partnerOverlayTabIsActive) private var active
    @Environment(\.partnerOverlayContentScrolls) private var scrolls

    var body: some View {
        if let model, active, !scrolls {
            GeometryReader { proxy in
                PartnerRegionMarker(scene: model.surroundings, region: region, frame: proxy.frame(in: .global))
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
    let scene: PartnerOverlayScene
    let region: PartnerOverlayRegion
    let frame: CGRect

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.scene = scene
        marker.region = region
        marker.measuredSize = frame.size
        marker.report()
    }

    static func dismantleUIView(_ marker: Marker, coordinator: ()) {
        marker.removeRegion()
    }

    final class Marker: UIView {
        weak var scene: PartnerOverlayScene?
        // Only the origin needs a view. A full-size UIKit view can obscure the controls
        // it measures from accessibility hit testing even with interaction disabled.
        var measuredSize = CGSize.zero
        var region = PartnerOverlayRegion.avoid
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
                let rect = CGRect(origin: .zero, size: measuredSize)
                guard let window, !rect.isEmpty else { return removeRegion() }
                let owner = Array(PaeoniaAppWindow.presentedControllers).last { controller in
                    controller.viewIfLoaded.map { self.isDescendant(of: $0) } == true
                }
                scene?.report(
                    id: ObjectIdentifier(self), region: region, frame: convert(rect, to: window), owner: owner)
            }
        }

        func removeRegion() {
            let id = ObjectIdentifier(self)
            DispatchQueue.main.async { [weak scene] in scene?.remove(id) }
        }
    }
}

@MainActor @Observable
final class PartnerOverlayScene {
    struct Mark: Equatable {
        let region: PartnerOverlayRegion
        let frame: CGRect
        let owner: ObjectIdentifier?
    }

    struct Cover: Equatable {
        let id: ObjectIdentifier
        let frame: CGRect
        let alert: Bool
    }

    struct Slide: Equatable {
        var progress: CGFloat = 0
        var interactive = false
    }

    @ObservationIgnored var endVisit: ((PartnerOverlayLayout.Visit) -> Void)?
    private(set) var marks: [ObjectIdentifier: Mark] = [:]
    private(set) var cover: Cover?
    var slide = Slide()

    func report(id: ObjectIdentifier, region: PartnerOverlayRegion, frame: CGRect, owner: UIViewController?) {
        let mark = Mark(region: region, frame: frame, owner: owner.map(ObjectIdentifier.init))
        if marks[id] != mark { marks[id] = mark }
        if let owner, cover?.id == mark.owner { refreshCover(owner) }
    }

    func remove(_ id: ObjectIdentifier) {
        guard marks[id] != nil else { return }
        marks[id] = nil
        endVisit?(.screen(id))
    }

    func refreshCover(_ opening: UIViewController? = nil) {
        guard let controller = opening ?? Array(PaeoniaAppWindow.presentedControllers).last else {
            cover = nil
            return
        }
        let presentation = controller.presentationController
        let frame = presentation.flatMap { sheet in
            sheet.containerView?.convert(sheet.frameOfPresentedViewInContainerView, to: nil)
        } ?? .zero
        let current = Cover(id: ObjectIdentifier(controller), frame: frame, alert: controller is UIAlertController)
        if cover != current { cover = current }
    }
}

extension View {
    func followingPartnerCovers(_ model: CallOverlayModel) -> some View {
        let scene = model.surroundings
        return onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillOpen)) { notification in
            guard let controller = PaeoniaAppWindow.cover(in: notification) else { return }
            scene.refreshCover(controller)
            controller.transitionCoordinator?.animate(alongsideTransition: nil) { _ in scene.refreshCover() }
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverDidClose)) { _ in
            DispatchQueue.main.async {
                let previous = scene.cover?.id
                scene.refreshCover()
                if let previous, scene.cover?.id != previous { model.endVisit(.screen(previous)) }
            }
        }
        .onPreferenceChange(PaeoniaBannerBottomEdgeKey.self) { model.controlsTop = $0 }
        .onPreferenceChange(CallBubbleBottomEdgeKey.self) { model.panelTop = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in scene.refreshCover() }
    }
}

struct CallBubbleBottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

extension View {
    /// Where the bubble must stay above, in global coordinates, such as the top of the game chat
    /// panel. The bubble also stays above the bottom controls that `paeoniaBannerBottomEdge` reports,
    /// such as a chat's composer.
    func callBubbleBottomEdge(_ edge: CGFloat?) -> some View {
        preference(key: CallBubbleBottomEdgeKey.self, value: edge)
    }
}

extension CallOverlayModel {
    func showAvatar(at result: PartnerPosition) {
        avatarSpot = result.spot
        isDocked = result.docked
        avatarNeedsTab = result.needsTab
    }

    func endVisit(_ visit: PartnerOverlayLayout.Visit) {
        if bubble.adjustments[visit] != nil { bubble.adjustments[visit] = nil }
        if screenWindow?.adjustments[visit] != nil { screenWindow?.adjustments[visit] = nil }
    }

    func placement(in proxy: GeometryProxy) -> CallBubblePlacement {
        placement(in: proxy.frame(in: .global))
    }

    func placement(in frame: CGRect) -> CallBubblePlacement {
        let layout = PartnerOverlayLayout(
            scene: surroundings, frame: frame, controlsTop: controlsTop, panelTop: panelTop)
        return CallBubblePlacement(size: frame.size, layout: layout)
    }
}
