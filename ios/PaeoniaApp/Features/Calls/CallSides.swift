import SwiftUI

/// The lines the call screen's controls share, as the screen is drawn, so nothing lines up by a sum of its own
/// (the developer, 2026-12-05). Everything at the screen's sides sits `inset` in from the safe area: the title and
/// •••, the inset picture and the front-camera button. The call's buttons, the camera row and the rotate buttons fill
/// `column`, which on a phone is the same two lines and on an iPad a centered `PaeoniaSpacing.focusedContentWidth`,
/// so five buttons never spread across a wide screen. While the controls hide, what stays sits `inset` in from the
/// display's edges too (`CallHiddenCorners`).
nonisolated struct CallSides: Equatable, Sendable {
    static let inset = PaeoniaSpacing.screenHorizontalPadding

    let screen: ClosedRange<CGFloat>
    let column: ClosedRange<CGFloat>

    var columnWidth: CGFloat {
        column.upperBound - column.lowerBound
    }

    init(display: CGSize, safeArea: EdgeInsets) {
        let start = safeArea.leading + Self.inset
        let end = max(start, display.width - safeArea.trailing - Self.inset)
        let width = min(end - start, PaeoniaSpacing.focusedContentWidth)
        let middle = (start + end) / 2
        screen = start...end
        column = (middle - width / 2)...(middle + width / 2)
    }
}
