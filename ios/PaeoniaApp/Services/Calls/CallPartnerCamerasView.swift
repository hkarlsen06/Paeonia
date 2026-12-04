import SwiftUI
import UIKit

/// What Picture in Picture shows while the partner sends both cameras: each lane's picture in the
/// crop the call screen shows it in, the main lane's first, where the call screen puts them
/// (`CallTileArrangement.cells`). When the partner swaps their main camera the two pictures change
/// places inside this one view, so the window never changes what it shows from.
final class CallPartnerCamerasView: UIView {
    private let pictures: CallByLane<CallVideoLayerView>
    private var arrangement = CallTileArrangement.split(main: .partner(.first), other: .partner(.second))
    private var shapes = CallByLane(repeating: CallStripShape.fallback)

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

    /// The shape of `video`'s picture (`CallSession.layoutAspectRatio`), so a crop that changes, such as
    /// when a phone turns, changes the window too.
    static func ratio(of video: CallStageVideo, shapes: CallByLane<CGFloat>) -> CGFloat {
        guard case let .partner(lane) = video else { return CallStripShape.fallback }
        return shapes[lane]
    }

    func show(_ arrangement: CallTileArrangement, shapes: CallByLane<CGFloat>) {
        self.arrangement = arrangement
        self.shapes = shapes
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for cell in cells(in: bounds) {
            guard case let .partner(lane) = cell.video else { continue }
            pictures[lane].frame = cell.frame
            pictures[lane].layer.cornerRadius = cell.cornerRadius
            pictures[lane].layer.cornerCurve = .continuous
        }
    }

    func framing(in bounds: CGRect) -> CallCameraFraming? {
        let cells = cells(in: bounds)
        return CallCameraFraming(CallByLane { lane in cells.first { $0.video == .partner(lane) }?.frame })
    }

    private func cells(in bounds: CGRect) -> [CallTileArrangement.Cell] {
        arrangement.cells(in: bounds, role: .preview, insetEdge: .leading) {
            Self.ratio(of: $0, shapes: self.shapes)
        }
    }
}
