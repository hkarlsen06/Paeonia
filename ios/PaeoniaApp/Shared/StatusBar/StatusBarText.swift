import SwiftUI
import UIKit

/// Turns the status bar's text dark while a view that asks for it is in front. The app is always in
/// dark mode, so iOS keeps the text white and never looks at the picture behind it. The text belongs
/// to the topmost window that covers the screen, so an empty window that takes no touches sets it,
/// and nothing else in the app changes.
@MainActor
final class StatusBarText {
    static let shared = StatusBarText()

    /// The call screen is up, over everything the app shows.
    var isUnderCall = false {
        didSet { update() }
    }

    private var anchors: [ObjectIdentifier: () -> StatusBarTextAnchor.AnchorView?] = [:]
    private var window: UIWindow?
    private var watch: Task<Void, Never>?

    /// Where the status bar's text lies on the window. Nil when the window is not under the status bar, such as
    /// a small one on an iPad.
    static var frame: CGRect? {
        guard let window = PaeoniaAppWindow.window,
              let height = window.windowScene?.statusBarManager?.statusBarFrame.height, height > 0
        else { return nil }
        let width = window.bounds.width, column = window.safeAreaInsets.right
        // An iPhone Duo's clock stands in a column on the right, 33 points down unfolded and 85 folded. iOS says
        // its status bar is 2 points high, and leaves no safe area at the top.
        if window.safeAreaInsets.top == 0, column > 0 {
            return CGRect(x: width - column, y: 32, width: column, height: 120)
        }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    fileprivate func changed(_ anchor: StatusBarTextAnchor.AnchorView) {
        anchors[ObjectIdentifier(anchor)] = anchor.wantsDarkText && anchor.window != nil
            ? { [weak anchor] in anchor } : nil
        update()
    }

    private func update() {
        anchors = anchors.filter { $0.value() != nil }
        let isDark = !isUnderCall && anchors.values.contains { $0()?.isInFront == true }
        if isDark { show() } else { hide() }
        guard !anchors.isEmpty else {
            watch?.cancel()
            watch = nil
            return
        }
        guard watch == nil else { return }
        // No view hears that a sheet, an alert or the system's photo picker covers it. This runs
        // only while a view on screen asks for dark text.
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self?.update()
            }
        }
    }

    private func show() {
        if window == nil, let scene = PaeoniaAppWindow.window?.windowScene {
            let window = PassiveWindow(windowScene: scene)
            // Above the call's bubble and the partner's avatar, and below the app lock's cover.
            window.windowLevel = .normal + 2
            window.backgroundColor = .clear
            window.accessibilityElementsHidden = true
            window.rootViewController = DarkTextController()
            self.window = window
        }
        if window?.isHidden == true { window?.isHidden = false }
    }

    /// The next one is new. A window that was hidden while an iPhone Duo folded took the whole status bar away
    /// when it showed again.
    private func hide() {
        window?.isHidden = true
        window = nil
    }

    private final class PassiveWindow: UIWindow {
        override var canBecomeKey: Bool { false }
        override func point(inside _: CGPoint, with _: UIEvent?) -> Bool { false }
    }

    private final class DarkTextController: UIViewController {
        override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
    }
}

extension View {
    /// Dark status bar text while this view is in front, and `isDark`.
    func darkStatusBarText(_ isDark: Bool) -> some View {
        modifier(DarkStatusBarText(isDark: isDark))
    }
}

extension EnvironmentValues {
    /// False while something above the picture, such as the offline notice, lies behind the status bar.
    @Entry var isPictureBehindStatusBar = true
}

private struct DarkStatusBarText: ViewModifier {
    let isDark: Bool
    @Environment(\.isPictureBehindStatusBar) private var isPictureBehind

    func body(content: Content) -> some View {
        content.background(StatusBarTextAnchor(isDark: isDark && isPictureBehind))
    }
}

struct StatusBarTextAnchor: UIViewRepresentable {
    let isDark: Bool

    func makeUIView(context _: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AnchorView, context _: Context) {
        view.wantsDarkText = isDark
    }

    static func dismantleUIView(_ view: AnchorView, coordinator _: ()) {
        view.wantsDarkText = false
    }

    final class AnchorView: UIView {
        var wantsDarkText = false {
            didSet { if wantsDarkText != oldValue { StatusBarText.shared.changed(self) } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            StatusBarText.shared.changed(self)
        }

        /// Nothing is presented over the screen this is on.
        var isInFront: Bool {
            guard var top = window?.rootViewController else { return false }
            while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
            return isDescendant(of: top.view)
        }
    }
}
