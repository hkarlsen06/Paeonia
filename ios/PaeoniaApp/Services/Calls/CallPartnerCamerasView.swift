import SwiftUI
import UIKit

/// What Picture in Picture shows while the partner sends both cameras: each lane's picture whole,
/// the main lane's first, where the call screen puts them (`CallTileArrangement.cells`). When
/// the partner swaps their main camera the two pictures change places inside this one view, so the
/// window never changes what it shows from.
final class CallPartnerCamerasView: UIView {
    private let pictures: CallByLane<CallVideoLayerView>
    private var arrangement = CallTileArrangement.split(
        main: .partner(.first), other: .partner(.second), isSquare: false)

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

    /// Each picture of both cameras has its crop's shape (`CallCameraCrop`).
    static func ratio(of video: CallStageVideo, in arrangement: CallTileArrangement) -> CGFloat {
        guard case let .split(main, _, isSquare) = arrangement else { return CallCameraCrop.other.aspectRatio }
        return CallCameraCrop.ofBothCameras(isMain: video == main, usesSquares: isSquare).aspectRatio
    }

    func show(_ arrangement: CallTileArrangement) {
        self.arrangement = arrangement
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cells = arrangement.cells(in: bounds, role: .preview, insetEdge: .leading) {
            Self.ratio(of: $0, in: self.arrangement)
        }
        for cell in cells {
            guard case let .partner(lane) = cell.video else { continue }
            pictures[lane].frame = cell.frame
            pictures[lane].layer.cornerRadius = cell.cornerRadius
            pictures[lane].layer.cornerCurve = .continuous
        }
    }
}
