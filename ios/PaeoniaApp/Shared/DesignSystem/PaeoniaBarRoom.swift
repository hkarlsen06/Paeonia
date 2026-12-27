import SwiftUI

/// How much the bar has room for after the tabs in an iPad window. With less, iOS moves the last
/// buttons into its "..." menu. The widths are measured with English tabs, the wider of the two languages.
package nonisolated enum PaeoniaBarRoom: Comparable, Sendable {
    /// Two buttons, as on an upright iPad mini.
    case twoButtons
    /// Three buttons or a long one, as on an upright 11-inch iPad.
    case allButtons
    /// The partner's avatar after them, as on an iPad on its side, an upright 13-inch iPad and
    /// an unfolded iPhone Duo. With less, the avatar floats under the bar.
    case buttonsAndAvatar

    package init(windowWidth: CGFloat) {
        self = switch windowWidth {
        case ..<800: .twoButtons
        case ..<920: .allButtons
        default: .buttonsAndAvatar
        }
    }
}

extension View {
    package func onBarRoomChange(_ action: @escaping (PaeoniaBarRoom) -> Void) -> some View {
        onGeometryChange(for: PaeoniaBarRoom.self) { PaeoniaBarRoom(windowWidth: $0.size.width) } action: { action($0) }
    }
}
