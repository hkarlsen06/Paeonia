import SwiftUI
import UIKit

extension View {
    /// Lets a swipe in from the right edge of the screen pull the couple chat ("Just us")
    /// over this view, on any tab. The chat follows the finger, and lets go open past a
    /// third of the screen or on a flick. A finger at the chat's left edge drags it away the
    /// same way, back to the screen it covered, and its back button and a swipe right on the
    /// messages slide it away too. `isPresented` is true while it is open, and setting it
    /// slides the chat in, such as from Message on the partner's avatar.
    ///
    /// The swipe works on the right edge of `coupleChatWindowAbove` too, which steps aside as the
    /// chat comes in and comes back if it goes back.
    func coupleChatSlideOver(isPresented: Binding<Bool>, isEnabled: Bool) -> some View {
        modifier(CoupleChatSlideOver(isPresented: isPresented, isEnabled: isEnabled))
    }
}

/// Where the couple chat is between the right edge and covering the screen.
private enum CoupleChatSlidePosition: Equatable {
    case hidden
    /// Following a finger, with the chat this far in from the right edge. The finger came in
    /// from the screen's right edge to open it, or from the chat's left edge to close it.
    case dragging(CGFloat, from: CoupleChatEdgeSwipe.Edge)
    case shown
}

private struct CoupleChatSlideOver: ViewModifier {
    /// Past this share of the screen, counting where the finger's speed would carry it, the
    /// chat ends up where the finger was taking it when the finger lets go.
    private static let settleFraction: CGFloat = 1 / 3
    @Binding var isPresented: Bool
    let isEnabled: Bool
    @Environment(\.callBubbleSource) private var callOverlay
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.coupleChatWindowAbove) private var windowAbove
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var position = CoupleChatSlidePosition.hidden
    /// On screen from the start of the swipe until the chat has slid away again.
    @State private var isMounted = false
    /// Read once and kept, so the next swipe shows the chat from its first frame.
    @State private var chat: ThreadChatViewModel?
    @State private var width: CGFloat = 0
    /// The keyboard on screen is the chat's. It stays so until it is gone, which can be
    /// after the chat has slid away.
    @State private var chatHasKeyboard = false
    /// The window above that stepped aside for the swipe in progress.
    @State private var steppedAside: CoupleChatWindowAbove?

    private var slide: Animation? {
        reduceMotion ? nil : PaeoniaMotion.panelSlide
    }

    private var draggingEdge: CoupleChatEdgeSwipe.Edge? {
        if case .dragging(_, let edge) = position { return edge }
        return nil
    }

    /// The chat is open, or a finger is taking it away.
    private var isOpen: Bool {
        position == .shown || draggingEdge == .left
    }

    private var offset: CGFloat {
        switch position {
        case .hidden: width
        case .dragging(let distance, _): max(0, width - distance)
        case .shown: 0
        }
    }

    func body(content: Content) -> some View {
        // The screens under the chat keep their layout while its keyboard is up, so a game
        // or a drawing is not squeezed, and drawn again smaller, out of sight.
        let keyboardIsChats = isMounted || chatHasKeyboard
        return reacting(
            to: content
                .environment(\.keyboardBelongsElsewhere, keyboardIsChats)
                .ignoresSafeArea(.keyboard, edges: keyboardIsChats ? .bottom : [])
                .accessibilityHidden(true, isEnabled: position == .shown)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .background { edgeSwipes }
                .overlay { if isMounted { slideOver } }
                .onChange(of: position) { _, _ in
                    let progress = width > 0 ? max(0, min(1, 1 - offset / width)) : 0
                    callOverlay?.surroundings.slide = .init(
                        progress: reduceMotion ? (isOpen ? 1 : 0) : progress,
                        // A tap also mounts the chat at the right edge before sliding it in.
                        interactive: draggingEdge == .left || (draggingEdge == .right && !isPresented))
                }
        )
    }

    private func reacting(to view: some View) -> some View {
        view
            .task(id: PrewarmKey(
                isEnabled: isEnabled, isAvailable: chatContext.isAvailable, coupleID: chatContext.coupleID
            )) {
                await prewarmChatIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if isMounted { chatHasKeyboard = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                chatHasKeyboard = false
            }
            .onChange(of: chatContext.coupleID) { _, _ in
                chat = nil
                hide()
            }
            .onChange(of: isPresented) { _, isPresented in
                if isPresented, position != .shown {
                    slideIn()
                } else if !isPresented, isOpen {
                    hide()
                }
            }
    }

    private var edgeSwipes: some View {
        ZStack {
            // Off while the chat is open, so its own swipes near the edge work, but on for the
            // whole of a swipe, which shows the chat and so ends the screen's `isEnabled`.
            CoupleChatEdgeSwipe(
                edge: .right,
                isEnabled: (draggingEdge == .right && steppedAside == nil) || opens,
                reach: CoupleChatEdgeSwipe.edgeWidth,
                onBegan: begin,
                onChanged: { position = .dragging($0, from: .right) },
                onEnded: { end(projectedDistance: $0) }
            )
            // Like the system's back swipe, which a chat at the root of its stack doesn't have.
            CoupleChatEdgeSwipe(
                edge: .left,
                isEnabled: isOpen,
                onBegan: { position = .dragging(width, from: .left) },
                onChanged: { position = .dragging(width - $0, from: .left) },
                onEnded: endClosing(projectedDistance:)
            )
            windowAboveSwipe
        }
    }

    private var slideOver: some View {
        let progress = width > 0 ? 1 - offset / width : 0
        return ZStack {
            Color.black.opacity(0.3 * progress)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            Group {
                if let chat {
                    ThreadChatScreen(viewModel: chat, presentation: .slideOver, onClose: close)
                } else {
                    Color.paeoniaBackgroundPrimary.ignoresSafeArea()
                }
            }
            // The shadow falls from a shape behind the chat. On a phone, a shadow on the chat
            // itself keeps every touch from the photo picker in its drawer, which runs in
            // another process.
            .background {
                Color.paeoniaBackgroundPrimary
                    .ignoresSafeArea()
                    .shadow(color: .paeoniaShadow.paeoniaShade(.soft).opacity(progress), radius: 16)
            }
            .modifier(PanelSlide(offset: offset, axis: .horizontal))
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, close)
        }
    }

    private struct PrewarmKey: Equatable {
        let isEnabled: Bool
        let isAvailable: Bool
        let coupleID: UUID?
    }

    /// Reads the couple chat's view model from the local store once the host settles,
    /// so the first swipe slides in real messages instead of a blank surface. Mounting
    /// `ThreadChatScreen` still waits for the swipe, so read marks and live updates do not start early.
    private func prewarmChatIfNeeded() async {
        guard isEnabled, chatContext.isAvailable, chat == nil, let coupleID = chatContext.coupleID else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, chat == nil, chatContext.coupleID == coupleID else { return }
        let model = await chatContext.makeViewModel(subject: .couple, header: nil)
        guard !Task.isCancelled, chat == nil, chatContext.coupleID == coupleID else { return }
        chat = model
    }

    private func begin() {
        PaeoniaKeyboard.dismiss()
        isMounted = true
        position = .dragging(0, from: .right)
        guard chat == nil, let coupleID = chatContext.coupleID else { return }
        Task {
            let model = await chatContext.makeViewModel(subject: .couple, header: nil)
            // Another couple's chat never shows, even when the couple changed while it was read.
            guard chat == nil, chatContext.coupleID == coupleID else { return }
            chat = model
        }
    }

    /// Opens the chat without a swipe.
    private func slideIn() {
        guard chatContext.isAvailable else {
            isPresented = false
            return
        }
        begin()
        Task {
            await Self.waitUntilMounted()
            guard isPresented, isMounted else { return }
            withAnimation(slide) { position = .shown }
            AccessibilityNotification.ScreenChanged().post()
        }
    }

    /// Says whether the chat opened.
    @discardableResult
    private func end(projectedDistance: CGFloat) -> Bool {
        guard projectedDistance > width * Self.settleFraction else {
            hide()
            return false
        }
        PaeoniaHaptics.selection()
        SwipeLessons[.justUs].swiped()
        withAnimation(slide) { position = .shown }
        isPresented = true
        AccessibilityNotification.ScreenChanged().post()
        return true
    }

    private func endClosing(projectedDistance: CGFloat) {
        if projectedDistance > width * Self.settleFraction {
            PaeoniaHaptics.selection()
            close()
        } else {
            withAnimation(slide) { position = .shown }
        }
    }

    /// The person closed the chat. Someone who keeps opening it with a tap gets one tip about the
    /// swipe once it has slid away, over the screen it covered, where the swipe works.
    private func close() {
        hide {
            guard SwipeLessons[.justUs].takeTip() else { return }
            bannerCenter.show(.info(message: String(localized: .chatsCoupleChatSwipeTip), systemImage: "hand.draw"))
        }
    }

    private func hide(then done: @escaping () -> Void = {}) {
        guard isMounted else { return }
        let wasShown = isOpen
        PaeoniaKeyboard.dismiss()
        isPresented = false
        withAnimation(slide) {
            position = .hidden
        } completion: {
            guard position == .hidden else { return }
            isMounted = false
            callOverlay?.endVisit(.justUs)
            if wasShown { AccessibilityNotification.ScreenChanged().post() }
            done()
        }
    }
}

extension CoupleChatSlideOver {
    /// The chat is built at the edge first, and slides in once it is on screen.
    private static func waitUntilMounted() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// A swipe can open the chat now.
    private var opens: Bool {
        isEnabled && chatContext.isAvailable && !isMounted
    }

    /// The swipe in from the right edge of the window above, which keeps its window to the end.
    @ViewBuilder private var windowAboveSwipe: some View {
        if let window = steppedAside?.window ?? windowAbove?.window {
            CoupleChatEdgeSwipe(
                edge: .right,
                window: window,
                isEnabled: steppedAside != nil || (windowAbove != nil && opens),
                onBegan: {
                    guard let windowAbove, windowAbove.stepAside() else { return }
                    steppedAside = windowAbove
                    begin()
                },
                onChanged: { if steppedAside != nil { position = .dragging($0, from: .right) } },
                onEnded: { distance in
                    guard let window = steppedAside else { return }
                    steppedAside = nil
                    if !end(projectedDistance: distance) { window.comeBack() }
                }
            )
        }
    }
}
