import SwiftUI
import UIKit

/// Over the app's screens and its forms, and under a call's bubble and the app lock's cover.
final class MemoryMomentWindow: UIWindow {
    /// Returns whether a touch on the bar goes on to the bar.
    var touchedBar: () -> Bool = { false }

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 0.5)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let bar = safeAreaInsets.top + MemoryMomentStage.barHeight
        if event?.type == .touches, point.y < bar, touchedBar() { return nil }
        return super.hitTest(point, with: event)
    }
}

final class MemoryMomentController: UIHostingController<MemoryMomentStage> {
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

/// What a moment draws over the whole window, the form included. It takes the touch that ends the moment.
struct MemoryMomentStage: View {
    /// The memory's bar, below the status bar.
    static let barHeight: CGFloat = 52

    let run: MemoryMomentRun
    let onEnd: () -> Void

    var body: some View {
        GeometryReader { window in
            ZStack {
                Color.clear
                if !run.reduceMotion, run.style != .develop {
                    TimelineView(.animation) { timeline in
                        let time = run.time(at: timeline.date)
                        if run.style == .print {
                            MemoryPrintStage(run: run, time: time, window: window.size, insets: window.safeAreaInsets)
                        } else {
                            MemoryPageTurn(run: run, time: time, window: window.size)
                        }
                    }
                }
            }
            // An iPad that turns, or a window that changes size, would leave what is drawn here in the wrong place.
            .onChange(of: window.size, onEnd)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onEnd() })
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            onEnd()
        }
        .accessibilityHidden(true)
    }
}
