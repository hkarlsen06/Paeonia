import SwiftUI
import UIKit

/// Puts the overlay in a window of its own above the app's, below the app lock's cover. The
/// window takes touches only on the bubble, the ring pill or the partner's avatar while the call is
/// small or there is none, so the app under it works.
@MainActor
final class CallOverlayWindowController {
    private var window: CallOverlayWindow?
    /// The window, once installed.
    var uiWindow: UIWindow? { window }
    private var hideTask: Task<Void, Never>?
    /// The app window's root view, while it hides under the call screen.
    private weak var hiddenApp: UIView?

    func install(_ root: some View, model: CallOverlayModel) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.overrideUserInterfaceStyle = .dark
        let window = CallOverlayWindow(windowScene: scene)
        window.model = model
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = true
        self.window = window
        model.coversAppDidChange = { [weak self] covers in self?.hideApp(covers) }
    }

    func show(_ layer: CallOverlayModel.Layer) {
        guard let window, let model = window.model else { return }
        hideTask?.cancel()
        if layer == .hidden || !window.isHidden {
            model.shownLayer = layer
        } else {
            // The window shows first, so the layer's entrance animates.
            DispatchQueue.main.async { if model.layer == layer { model.shownLayer = layer } }
        }
        window.rootViewController?.view.accessibilityViewIsModal = layer == .screen
        StatusBarText.shared.isUnderCall = layer == .screen
        switch layer {
        case .hidden:
            // After the screen, the bubble or the pill has left.
            hideTask = Task {
                try? await Task.sleep(for: CallOverlayModel.layerSettles)
                guard !Task.isCancelled else { return }
                window.isHidden = true
                // A finger still on the window when it hid never lifts from it.
                model.windowTouched(false)
            }
        case .screen:
            // The keyboard sits above every window.
            PaeoniaKeyboard.dismiss()
            window.isHidden = false
            UIAccessibility.post(notification: .screenChanged, argument: window.rootViewController?.view)
        case .bubble, .ring, .rejoin, .presence:
            window.isHidden = false
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }

    func remove() {
        hideTask?.cancel()
        window?.model?.coversAppDidChange = nil
        StatusBarText.shared.isUnderCall = false
        hideApp(false)
        window?.isHidden = true
        window = nil
    }

    /// Under the call screen the app's window still goes to the compositor, which walks its layer
    /// tree on every frame. The root view hides, not the window, so the key window and the status
    /// bar stay where they are and no view controller hears that it disappeared.
    private func hideApp(_ hidden: Bool) {
        if hidden, window?.isHidden == false {
            hiddenApp = PaeoniaAppWindow.rootViewController?.view
            hiddenApp?.isHidden = true
        } else if !hidden {
            hiddenApp?.isHidden = false
            hiddenApp = nil
        }
    }
}

private final class CallOverlayWindow: UIWindow {
    var model: CallOverlayModel?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        model?.touchArea.contains(point) ?? false
    }

    /// Before any gesture sees the touch, because a finger on the full call screen can drag it down
    /// and show the app under it.
    override func sendEvent(_ event: UIEvent) {
        if event.type == .touches, let touches = event.touches(for: self) {
            model?.windowTouched(touches.contains { [.began, .moved, .stationary].contains($0.phase) })
        }
        super.sendEvent(event)
    }
}
