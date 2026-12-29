import AVKit
import SwiftUI

extension View {
    /// The volume buttons, Camera Control and a press on AirPods act as the shutter while `isOn`. Off, during
    /// a call, and while a sheet, cover or alert is over this screen, they do what they do in any other app.
    func cameraButtons(
        isOn: Bool, onPressBegan: @escaping () -> Void, onPressEnded: @escaping (_ cancelled: Bool) -> Void
    ) -> some View {
        modifier(CameraButtonsModifier(isOn: isOn, onPressBegan: onPressBegan, onPressEnded: onPressEnded))
    }
}

private struct CameraButtonsModifier: ViewModifier {
    let isOn: Bool
    let onPressBegan: () -> Void
    let onPressEnded: (_ cancelled: Bool) -> Void

    @Environment(CallCenter.self) private var calls: CallCenter?

    /// An ended call's screen can stay up, and the video message camera is on it.
    private var isInCall: Bool {
        calls?.session.map { !$0.isEnded } ?? false
    }

    func body(content: Content) -> some View {
        content.background {
            StoryCameraButtons(
                isOn: isOn && !isInCall, onPressBegan: onPressBegan, onPressEnded: onPressEnded
            )
            .accessibilityHidden(true)
        }
    }
}

/// UIKit's own interaction, because SwiftUI's `onCameraCaptureEvent` can't tell that a sheet covers it.
private struct StoryCameraButtons: UIViewRepresentable {
    let isOn: Bool
    let onPressBegan: () -> Void
    let onPressEnded: (_ cancelled: Bool) -> Void

    func makeUIView(context _: Context) -> ButtonsView {
        ButtonsView()
    }

    func updateUIView(_ view: ButtonsView, context _: Context) {
        view.onPressBegan = onPressBegan
        view.onPressEnded = onPressEnded
        view.isOn = isOn
    }

    static func dismantleUIView(_ view: ButtonsView, coordinator _: ()) {
        view.isOn = false
    }

    final class ButtonsView: UIView {
        var onPressBegan: () -> Void = {}
        var onPressEnded: (_ cancelled: Bool) -> Void = { _ in }
        var isOn = false {
            didSet { update() }
        }

        private var isPressed = false
        /// A sheet, cover or alert that has started to open, which UIKit may not list as presented yet.
        private weak var opening: UIViewController?
        private lazy var buttons = AVCaptureEventInteraction { [weak self] event in
            self?.handle(event.phase)
        }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            buttons.isEnabled = false
            addInteraction(buttons)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(willOpen), name: PaeoniaAppWindow.coverWillOpen, object: nil)
            center.addObserver(self, selector: #selector(didClose), name: PaeoniaAppWindow.coverDidClose, object: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update()
        }

        @objc private func willOpen(_ notification: Notification) {
            opening = PaeoniaAppWindow.cover(in: notification)
            update()
        }

        @objc private func didClose(_: Notification) {
            // It may still be up while this posts, so look once it is out.
            DispatchQueue.main.async { [weak self] in
                self?.opening = nil
                self?.update()
            }
        }

        /// The composer is a cover itself, so only what lies over its own screen counts.
        private var isCovered: Bool {
            let responders = sequence(first: self as UIResponder, next: \.next)
            guard let own = responders.lazy.compactMap({ $0 as? UIViewController }).first else { return false }
            let screens = sequence(first: own, next: \.parent)
            if let opening, !screens.contains(opening) { return true }
            return screens.contains { $0.presentedViewController != nil }
        }

        private func update() {
            let takesPresses = isOn && window != nil && !isCovered
            if buttons.isEnabled != takesPresses { buttons.isEnabled = takesPresses }
            // SwiftUI may be updating the screen now, and letting go changes the shutter it draws.
            if !takesPresses, isPressed { DispatchQueue.main.async { [weak self] in self?.end(cancelled: true) } }
        }

        private func handle(_ phase: AVCaptureEventPhase) {
            switch phase {
            case .began:
                guard buttons.isEnabled, !isPressed else { return }
                isPressed = true
                onPressBegan()
            case .ended: end(cancelled: false)
            case .cancelled: end(cancelled: true)
            @unknown default: end(cancelled: true)
            }
        }

        private func end(cancelled: Bool) {
            guard isPressed else { return }
            isPressed = false
            onPressEnded(cancelled)
        }
    }
}
