import CoreGraphics
import SwiftUI
import Testing
@testable import PaeoniaApp

/// Picture in Picture lays its view out at zero size before it grows, and a frame that isn't finite makes
/// UIKit throw (DevPhone, 2026-12-01).
struct CallTileEmptyTests {
    @Test(arguments: [
        CallTileArrangement.whole(.partner(.first)),
        .split(main: .partner(.second), other: .partner(.first)),
        .inset(main: .local(.second), inset: .local(.first)),
    ], [CGRect.zero, CGRect(x: 0, y: 0, width: 160, height: 0), CGRect(x: 0, y: 0, width: 4, height: 4)])
    func aTileWithNoRoomGivesFiniteFrames(arrangement: CallTileArrangement, tile: CGRect) {
        for role in [CallTileRole.preview, .split, .fill] {
            let cells = arrangement.cells(in: tile, role: role, insetEdge: .leading) { _ in 3.0 / 4 }
            for cell in cells {
                let frame = cell.frame
                let isFinite = frame.minX.isFinite && frame.minY.isFinite
                    && frame.width.isFinite && frame.height.isFinite
                #expect(isFinite, "\(role) \(frame)")
            }
        }
    }
}
