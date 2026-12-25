import SwiftUI

/// A short message over the front screen, for a screen in a module. The app's `PaeoniaBannerCenter` shows it.
package struct PaeoniaNotice: Equatable {
    package enum Style: Equatable {
        case error, info
    }

    package let style: Style
    package let message: String
    /// The message stops applying when the network comes back.
    package let isUntilOnline: Bool

    package static func error(message: String, isUntilOnline: Bool = false) -> Self {
        Self(style: .error, message: message, isUntilOnline: isUntilOnline)
    }

    package static func info(message: String) -> Self {
        Self(style: .info, message: message, isUntilOnline: false)
    }
}

package protocol PaeoniaNoticeHost: AnyObject {
    func show(_ notice: PaeoniaNotice)
    /// Lets `content`, such as a sheet, show the notices while it covers the screen under it.
    func showingNotices(over content: AnyView) -> AnyView
}

extension EnvironmentValues {
    /// `RootView` sets it beside the banner center, so every screen under the root has it.
    @Entry package var noticeHost: (any PaeoniaNoticeHost)?
}

extension View {
    /// A sheet covers the notices of the screen under it, so it shows them itself.
    package func showsNotices() -> some View {
        modifier(PaeoniaNoticeModifier())
    }
}

private struct PaeoniaNoticeModifier: ViewModifier {
    @Environment(\.noticeHost) private var host

    func body(content: Content) -> some View {
        if let host {
            host.showingNotices(over: AnyView(content))
        } else {
            content
        }
    }
}
