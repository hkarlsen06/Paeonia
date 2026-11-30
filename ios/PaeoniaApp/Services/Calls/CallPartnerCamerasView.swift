import SwiftUI
import UIKit

/// What Picture in Picture shows while the partner sends both cameras: each lane's picture whole,
/// the main lane's first, where the call screen's halves put them (`CallTileArrangement.cells`). When
/// the partner swaps their main camera the two pictures change places inside this one view, so the
/// window never changes what it shows from.
final class CallPartnerCamerasView: UIView {
    private let pictures: CallByLane<CallVideoLayerView>
    private var arrangement = CallTileArrangement.halves(first: .partner(.first), second: .partner(.second))

    init(feeds: CallCameraFeeds) {
        pictures = feeds.lanes.map { $0.makeView() }
        super.init(frame: .zero)
        backgroundColor = .black
        for lane in CallCameraLane.allCases {
            addSubview(pictures[lane])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Every both-cameras picture is a square (`CallCameraCrop`).
    static func ratio(of _: CallStageVideo) -> CGFloat {
        CallCameraCrop.aspectRatio
    }

    func show(_ arrangement: CallTileArrangement) {
        self.arrangement = arrangement
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cells = arrangement.cells(in: bounds, role: .preview, insetEdge: .leading, ratio: Self.ratio(of:))
        for cell in cells {
            guard case let .partner(lane) = cell.video else { continue }
            pictures[lane].frame = cell.frame
            pictures[lane].layer.cornerRadius = cell.cornerRadius
            pictures[lane].layer.cornerCurve = .continuous
        }
    }
}
