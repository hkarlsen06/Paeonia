import QuartzCore
import SwiftUI
import UIKit

/// The system launch screen drawn again: `LaunchBackground` with `PaeoniaLaunchPetalMark`
/// centered at its own size, as `UILaunchScreen` in Info.plist shows them. A launch that
/// takes longer than `LaunchScreenCanvasView.spinnerDelay` shows a spinner under the mark.
/// Setting `isFading` fades it out with Core Animation. With the `.glow` look it is
/// `PaeoniaGlowBackground` instead, for a screen that fades in over that glow.
///
/// The first app surface builds in the same update that starts the fade, which took
/// 80 to 117 ms on an iPhone. A SwiftUI animation would lose that much of the fade.
/// Core Animation starts the fade when that update is drawn and plays all of it.
struct LaunchScreenCanvas: UIViewRepresentable {
    var look = LaunchScreenCanvasView.Look.launchScreen
    let isFading: Bool
    /// The fade has played out, or was cut off.
    let onFaded: () -> Void

    func makeUIView(context: Context) -> LaunchScreenCanvasView {
        LaunchScreenCanvasView(look: look)
    }

    func updateUIView(_ view: LaunchScreenCanvasView, context: Context) {
        view.onFaded = onFaded
        if isFading {
            view.fade()
        }
    }
}

final class LaunchScreenCanvasView: UIView {
    enum Look {
        case launchScreen
        case glow
    }

    /// How long the launch screen waits before it shows the spinner, so a quick launch shows none.
    static let spinnerDelay: CFTimeInterval = 1
    /// Counts from the first copy of the launch screen, which the cold launch draws. Each copy
    /// after it, which takes over in the same place, shows the spinner from the same moment, so
    /// the spinner doesn't fade in again when one copy hands over to the next.
    private static let spinnerShowsAt = CACurrentMediaTime() + spinnerDelay
    /// From the mark's center to the spinner's. The mark's image has a wide transparent margin,
    /// so this measures from the petals, which are about 64 pt tall: a 24 pt gap under them.
    private static let spinnerOffset: CGFloat = 66

    var onFaded: () -> Void = {}
    private var hasFaded = false
    /// Draws the glow with the same SwiftUI view as the screens, so the two match.
    private var glowHost: UIHostingController<PaeoniaGlowBackground>?
    private var spinner: UIActivityIndicatorView?

    init(look: Look) {
        super.init(frame: .zero)
        let content: UIView
        switch look {
        case .launchScreen:
            backgroundColor = UIColor(resource: .launchBackground)
            let mark = UIImageView(image: UIImage(resource: .paeoniaLaunchPetalMark))
            mark.contentMode = .center
            content = mark
        case .glow:
            let host = UIHostingController(rootView: PaeoniaGlowBackground())
            host.view.backgroundColor = .clear
            glowHost = host
            content = host.view
        }
        content.frame = bounds
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(content)
        if look == .launchScreen {
            addSpinner()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner?.center = CGPoint(x: bounds.midX, y: bounds.midY + Self.spinnerOffset)
    }

    /// The spinner fades in at `spinnerShowsAt`, with Core Animation so that turning UIKit
    /// animations off (`PresentingInPlace`) does not show it early.
    private func addSpinner() {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .paeoniaAccentPrimary
        spinner.startAnimating()
        addSubview(spinner)
        self.spinner = spinner
        let delay = Self.spinnerShowsAt - CACurrentMediaTime()
        guard delay > 0 else { return }
        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0
        fadeIn.toValue = 1
        fadeIn.beginTime = CACurrentMediaTime() + delay
        fadeIn.duration = PaeoniaMotion.motionDefault
        fadeIn.fillMode = .backwards
        spinner.layer.add(fadeIn, forKey: "fadeIn")
    }

    func fade() {
        guard !hasFaded else { return }
        hasFaded = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = PaeoniaMotion.motionDefault
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.delegate = FadeEnd { [weak self] in self?.onFaded() }
        layer.opacity = 0
        layer.add(fade, forKey: "fade")
    }
}

/// Calls `action` once the fade stops, whether it played out or was removed, for
/// example when the app goes to the background.
private final class FadeEnd: NSObject, CAAnimationDelegate {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        action()
    }
}
