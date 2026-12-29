import SwiftUI
import UIKit

/// How small the Games tab shows while a game's chat panel is open, and where.
nonisolated struct GameChatShrink: Equatable, Sendable {
    /// The screen's size as a share of its full size.
    let scale: CGFloat
    /// Where the shrunk screen's top left corner goes, in global coordinates.
    let origin: CGPoint
    /// The first row of the screen that shows, in global coordinates at full size. What is
    /// above it is cut off. 0 shows the screen from its top.
    let top: CGFloat
    /// How far the screens have moved down since the panel came, such as up again when a card over them
    /// goes. The small screen can't measure that itself.
    var moved: CGFloat = 0
}

extension EnvironmentValues {
    /// Set while the game chat panel is open (`GameChatPanel`).
    @Entry var gameChatShrink: GameChatShrink?
    /// How far the bottom of a game screen rises while its chat peeks up under it (`GameChatPeek`).
    @Entry var gameChatLift: CGFloat = 0
    /// Nil where the chat is not a panel, and while it is open.
    @Entry var gameChatPeek: GameChatPeek?
    /// A game's chat is open over the Games tab, or on its way there from a tap elsewhere.
    @Entry var gameChatIsOpen = false
}

/// Shrinks the game screen a little from its top and shows the top of its chat under it for a
/// moment, the way the swipe up opens it, so the person finds the swipe (`SwipeLessons`).
struct GameChatPeek {
    let show: @MainActor (GameKind) -> Void
    let hide: @MainActor () -> Void
}

/// A game screen's navigation bar shows something about the game, such as the score, and
/// not only the buttons every game has.
struct GameToolbarInfoKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Where a game screen's content starts under its navigation bar, in global coordinates,
/// when the bar holds nothing about the game. The chat panel then leaves the bar out of
/// the small screen. Nil keeps the bar.
struct GameChatContentTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// The top of a game screen's bottom controls (`PaeoniaBannerBottomEdgeKey`), in global
/// coordinates at full size, so the chat panel sizes the small screen the same while it is small.
struct GameChatControlsTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

extension View {
    /// Says a game screen's navigation bar shows something about the game, so the bar stays
    /// in view above the game's chat panel.
    func gameToolbarShowsInfo(_ shows: Bool = true) -> some View {
        preference(key: GameToolbarInfoKey.self, value: shows)
    }

    /// Makes a screen of the Games tab shrink above its game's chat panel, and open that
    /// chat on a swipe up. `kind` is the game the screen belongs to.
    func gameChatScreen(kind: GameKind) -> some View {
        modifier(GameChatScreen(kind: kind))
    }
}

/// A screen of the Games tab while a game's chat panel is open. The whole screen, with its
/// navigation bar, shows smaller above the panel and keeps running, the way a video stays
/// in view over its comments. The game's layout stays as it is: the chat's keyboard is not
/// the game's, so the screen does not make room for it.
struct GameChatScreen: ViewModifier {
    let kind: GameKind

    @Environment(\.gameChatShrink) private var shrink
    @Environment(\.gameChatLift) private var lift
    @Environment(\.gameChatPeek) private var peek
    @Environment(\.gameChatIsOpen) private var chatIsOpen
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Something over the Games tab, such as Just us, has the keyboard.
    @Environment(\.keyboardBelongsElsewhere) private var keyboardIsAnothers
    @Environment(\.threadChatContext) private var chat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The keyboard on screen is the chat's. It stays so until it is gone, which is
    /// after the panel has closed.
    @State private var chatHasKeyboard = false
    @State private var toolbarShowsInfo = false
    /// The screen's top edge under the navigation bar, in global coordinates at full size.
    @State private var contentTop: CGFloat?
    /// The screen as drawn, which is smaller while it is shrunk or lifted.
    @State private var drawn = DrawnScreen(frame: .zero, height: 0)
    /// The top of the bottom controls as drawn.
    @State private var drawnControlsTop: CGFloat?
    /// The person has touched the screen since it opened. A peek would move what they touch.
    @State private var touched = false

    /// On an iPad the chat is a sheet over the game, which stays as it is.
    private var chatIsSheet: Bool { chatIsOpen && horizontalSizeClass == .regular }

    private var swipeOpensChat: Bool {
        shrink == nil && chat.isAvailable && chat.openGameChat != nil
    }

    private var peekCanRun: Bool {
        swipeOpensChat && peek != nil && !chatIsOpen && !touched && !reduceMotion
    }

    func body(content: Content) -> some View {
        let keyboardIsChats = shrink != nil || chatIsSheet || chatHasKeyboard || keyboardIsAnothers
        content
            .onPreferenceChange(GameToolbarInfoKey.self) { toolbarShowsInfo = $0 }
            .onPreferenceChange(PaeoniaBannerBottomEdgeKey.self) { drawnControlsTop = $0 }
            .onGeometryChange(for: DrawnScreen.self) {
                DrawnScreen(frame: $0.frame(in: .global), height: $0.size.height)
            } action: { screen in
                drawn = screen
                // Only at full size. The shrink also scales what a screen reports.
                if shrink == nil, lift == 0 { contentTop = screen.frame.minY }
            }
            .onChange(of: shrink) { old, new in
                if new == nil, let old { contentTop = contentTop.map { $0 + old.moved } }
            }
            .preference(key: GameChatContentTopKey.self, value: toolbarShowsInfo ? nil : contentTop)
            .preference(key: GameChatControlsTopKey.self, value: fullSizeControlsTop)
            .environment(\.keyboardBelongsElsewhere, keyboardIsChats)
            .background { GameScreenShrinker(shrink: shrink, lift: lift, animates: !reduceMotion) }
            .background {
                GameChatSwipeUp(isEnabled: swipeOpensChat) {
                    if !touched { touched = true }
                } open: {
                    SwipeLessons[.gameChat].swiped()
                    chat.openGameChat?(kind, nil, nil)
                }
            }
            .task(id: peekCanRun) { await runPeek() }
            // The chat's keyboard would squeeze the game above the panel, and again on its way out.
            .ignoresSafeArea(.keyboard, edges: keyboardIsChats ? .bottom : [])
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if shrink != nil || chatIsSheet { chatHasKeyboard = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                chatHasKeyboard = false
            }
    }
}

/// A screen's frame in global coordinates and its height in its own, which the shrink
/// does not change.
nonisolated private struct DrawnScreen: Equatable, Sendable {
    let frame: CGRect
    let height: CGFloat
}

extension GameChatScreen {
    /// The top of the bottom controls where it is at full size. A shrunk screen that lays
    /// itself out again reports its controls where they are drawn, and the panel would
    /// otherwise make the screen larger each time it does.
    private var fullSizeControlsTop: CGFloat? {
        guard let drawnControlsTop, let contentTop, drawn.frame.height > 0 else { return nil }
        let top = contentTop + (shrink?.moved ?? 0)
        return top + (drawnControlsTop - drawn.frame.minY) * drawn.height / drawn.frame.height
    }

    /// A moment after the screen opens, the chat peeks up under it and goes back down. A
    /// touch, or the screen going away, ends the peek early.
    private func runPeek() async {
        guard peekCanRun, let peek, SwipeLessons[.gameChat].peekIsDue(at: .now, calendar: .current) else { return }
        // After the zoom into the game has settled.
        do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
        // A sheet such as the how-to-play cards would hide it.
        guard !PaeoniaAppWindow.isCovered else { return }
        SwipeLessons[.gameChat].peeked(at: .now)
        peek.show(kind)
        try? await Task.sleep(for: .seconds(1.4))
        peek.hide()
    }
}

/// Shrinks the navigation stack a game screen is in, on its layer.
///
/// The stack's view keeps its frame, and only the layer above it draws it smaller
/// (`sublayerTransform`). A transform on the view itself, which is what `scaleEffect` around
/// the stack sets, moves the view's frame, and UIKit then gives the screen a different safe
/// area and the game lays itself out again.
private struct GameScreenShrinker: UIViewRepresentable {
    let shrink: GameChatShrink?
    /// Draws the screen this much shorter, from its top, in its own proportions.
    let lift: CGFloat
    let animates: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context _: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let shrink = shrink
        let lift = lift
        let animates = animates
        // The navigation controller is found once the view is in a window.
        DispatchQueue.main.async {
            context.coordinator.apply(shrink, lift: lift, from: uiView, animates: animates)
        }
    }

    static func dismantleUIView(_: UIView, coordinator: Coordinator) {
        coordinator.restore()
    }

    @MainActor
    final class Coordinator {
        /// The corners of the small screen, at full size.
        private static let cornerRadius: CGFloat = 44
        private static let animationKey = "gameChatShrink"
        private weak var stack: UIView?

        func apply(_ shrink: GameChatShrink?, lift: CGFloat, from view: UIView, animates: Bool) {
            // A screen under another one is out of the window and leaves the stack to that one.
            guard view.window != nil, let stack = stack ?? view.gameNavigationController()?.view,
                let host = stack.superview
            else { return }
            self.stack = stack
            let transform = shrink.map { Self.transform($0, in: host) } ?? Self.transform(lift: lift, in: host)
            let layer = host.layer
            // Changing Reduce Motion mid-slide leaves the target unchanged, but must
            // still end the in-flight spring and release a departing panel's mask.
            if CATransform3DEqualToTransform(layer.sublayerTransform, transform) {
                guard !animates, layer.animation(forKey: Self.animationKey) != nil else { return }
                layer.removeAnimation(forKey: Self.animationKey)
                stack.layer.mask?.removeAnimation(forKey: Self.animationKey)
                if CATransform3DIsIdentity(transform) { stack.layer.mask = nil }
                return
            }
            let shown = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
            let mask = stack.layer.mask as? CAShapeLayer ?? Self.addMask(to: stack)
            let shownPath = mask.presentation()?.path ?? mask.path
            // Through the host, which the shrink does not move, so a screen already shrunk
            // or lifted gets the same first row.
            let top = shrink.map { host.convert(CGPoint(x: 0, y: $0.top), from: nil).y - stack.frame.minY }
            let path = Self.maskPath(for: stack, top: top, rounded: shrink != nil || lift > 0)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak stack, weak layer] in
                // Back at full size, where the mask would only cut the corners of the screen.
                guard let stack, let layer, CATransform3DIsIdentity(layer.sublayerTransform) else { return }
                stack.layer.mask = nil
            }
            layer.sublayerTransform = transform
            mask.path = path
            if animates {
                layer.add(Self.animation("sublayerTransform", from: shown, to: transform), forKey: Self.animationKey)
                mask.add(Self.animation("path", from: shownPath, to: path), forKey: Self.animationKey)
            } else {
                layer.removeAnimation(forKey: Self.animationKey)
                mask.removeAnimation(forKey: Self.animationKey)
            }
            CATransaction.commit()
        }

        func restore() {
            guard let stack else { return }
            stack.superview?.layer.removeAnimation(forKey: Self.animationKey)
            stack.superview?.layer.sublayerTransform = CATransform3DIdentity
            stack.layer.mask = nil
        }

        private static func animation(_ keyPath: String, from: Any?, to: Any?) -> CAAnimation {
            // Match PaeoniaMotion.panelSlide.
            let animation = CASpringAnimation(perceptualDuration: PaeoniaMotion.motionDefault, bounce: 0)
            animation.keyPath = keyPath
            animation.fromValue = from
            animation.toValue = to
            return animation
        }

        /// The mask gives the small or lifted screen round corners, like the phone's own, and
        /// cuts off what is above its first row.
        private static func addMask(to stack: UIView) -> CAShapeLayer {
            let mask = CAShapeLayer()
            mask.frame = stack.bounds
            mask.path = maskPath(for: stack, top: nil, rounded: false)
            stack.layer.mask = mask
            return mask
        }

        private static func maskPath(for stack: UIView, top: CGFloat?, rounded: Bool) -> CGPath {
            var rect = stack.bounds
            if let top {
                rect.size.height -= top - rect.minY
                rect.origin.y = top
            }
            return UIBezierPath(roundedRect: rect, cornerRadius: rounded ? cornerRadius : 0.1).cgPath
        }

        /// The screen's top stays where it is, so its navigation bar stays clear of the status bar.
        private static func transform(lift: CGFloat, in host: UIView) -> CATransform3D {
            let bounds = host.bounds
            guard lift > 0, bounds.height > lift else { return CATransform3DIdentity }
            let scale = (bounds.height - lift) / bounds.height
            let origin = host.convert(CGPoint(x: bounds.minX + bounds.width * (1 - scale) / 2, y: bounds.minY), to: nil)
            return transform(GameChatShrink(scale: scale, origin: origin, top: 0), in: host)
        }

        /// A sublayer transform works around its layer's anchor point, so the move makes
        /// up for the shrink towards that point.
        private static func transform(_ shrink: GameChatShrink, in host: UIView) -> CATransform3D {
            let origin = host.convert(shrink.origin, from: nil)
            let anchor = CGPoint(
                x: host.bounds.minX + host.bounds.width * host.layer.anchorPoint.x,
                y: host.bounds.minY + host.bounds.height * host.layer.anchorPoint.y
            )
            return CATransform3DMakeAffineTransform(
                CGAffineTransform(
                    a: shrink.scale, b: 0, c: 0, d: shrink.scale,
                    tx: origin.x - anchor.x * (1 - shrink.scale),
                    ty: origin.y - anchor.y * (1 - shrink.scale)
                )
            )
        }
    }
}
