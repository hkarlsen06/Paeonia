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
    /// While `peeks` is true the chat's edge peeks in from the right a moment and goes back,
    /// the way the swipe pulls it, as `SwipeLessons` allows. It peeks too each time
    /// `partnerOpened` grows while `partnerPeeks` is true, however well the person knows the
    /// swipe, because the partner is in the chat now. A tap on the edge while it shows slides
    /// the chat in, and a swipe that starts on it pulls the chat from there.
    ///
    /// Each time `lessons` grows the edge plays the swipe lesson: it springs in, tugs inward in
    /// time with three arrows and the words beside it, holds, and goes back. The Just us button's
    /// first tap starts it. When the lesson can't play, the chat opens.
    ///
    /// The swipe works on the right edge of `coupleChatWindowAbove` too, which steps aside as the
    /// chat comes in and comes back if it goes back.
    func coupleChatSlideOver( // swiftlint:disable:this function_parameter_count
        isPresented: Binding<Bool>, isEnabled: Bool, peeks: Bool, partnerOpened: Int, partnerPeeks: Bool,
        lessons: Int
    ) -> some View {
        modifier(
            CoupleChatSlideOver(
                isPresented: isPresented, isEnabled: isEnabled, peeks: peeks, partnerOpened: partnerOpened,
                partnerPeeks: partnerPeeks, lessons: lessons
            )
        )
    }
}

/// Where the couple chat is between the right edge and covering the screen.
private enum CoupleChatSlidePosition: Equatable {
    case hidden
    /// Just its edge, for a moment, so the person finds the swipe or sees the partner is in it.
    case peeking
    /// Following a finger, with the chat this far in from the right edge. The finger came in
    /// from the screen's right edge to open it, or from the chat's left edge to close it.
    case dragging(CGFloat, from: CoupleChatEdgeSwipe.Edge)
    case shown
}

private struct CoupleChatSlideOver: ViewModifier {
    /// Past this share of the screen, counting where the finger's speed would carry it, the
    /// chat ends up where the finger was taking it when the finger lets go.
    private static let settleFraction: CGFloat = 1 / 3
    /// How much of the chat shows while it peeks in.
    private static let peekWidth: CGFloat = 64
    /// How far the strip is pulled in past `peekWidth` during the lesson.
    private static let lessonTugDistance: CGFloat = 5
    /// The width the lesson's words and arrows may take left of the strip.
    fileprivate static let lessonHintRoom: CGFloat = 280

    @Binding var isPresented: Bool
    let isEnabled: Bool
    let peeks: Bool
    let partnerOpened: Int
    let partnerPeeks: Bool
    let lessons: Int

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
    /// How far in the chat was when the swipe began, which is the peek's width during a peek.
    @State private var swipeStart: CGFloat = 0
    /// The peek's strip is on screen instead of the chat, from the peek until it has gone
    /// back or a swipe has taken it over. The peek never reads the chat, so it marks nothing read.
    @State private var showsPeek = false
    /// The keyboard on screen is the chat's. It stays so until it is gone, which can be
    /// after the chat has slid away.
    @State private var chatHasKeyboard = false
    /// The peek for the partner opening the chat, which the screen changing ends early.
    @State private var partnerPeek: Task<Void, Never>?
    /// The swipe lesson, from the first frame of the strip to its going back.
    @State private var lessonTask: Task<Void, Never>?
    /// How far past its resting place the strip is pulled in during the lesson, in time with the arrows.
    @State private var lessonTug: CGFloat = 0
    /// Shows the words and arrows beside the strip, from when their first pulse starts.
    @State private var lessonHintStart: Date?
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
        case .peeking: width - Self.peekWidth - lessonTug
        case .dragging(let distance, _): max(0, width - distance)
        case .shown: 0
        }
    }

    func body(content: Content) -> some View {
        // The screens under the chat keep their layout while its keyboard is up, so a game
        // or a drawing is not squeezed, and drawn again smaller, out of sight.
        let keyboardIsChats = (isMounted && !showsPeek) || chatHasKeyboard
        return reacting(
            to: content
                .environment(\.keyboardBelongsElsewhere, keyboardIsChats)
                .ignoresSafeArea(.keyboard, edges: keyboardIsChats ? .bottom : [])
                .accessibilityHidden(true, isEnabled: position == .shown)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .background { edgeSwipes }
                .overlay { if isMounted { slideOver } }
                .onChange(of: position) { _, _ in
                    let progress = width > 0 && !showsPeek ? max(0, min(1, 1 - offset / width)) : 0
                    callOverlay?.surroundings.slide = .init(
                        progress: reduceMotion ? (isOpen ? 1 : 0) : progress,
                        // A tap also mounts the chat at the right edge before sliding it in.
                        interactive: draggingEdge == .left || (draggingEdge == .right && !isPresented))
                }
        )
    }

    private func reacting(to view: some View) -> some View {
        watchingPeeks(view)
            .task(id: PrewarmKey(
                isEnabled: isEnabled, isAvailable: chatContext.isAvailable, coupleID: chatContext.coupleID
            )) {
                await prewarmChatIfNeeded()
            }
            .onChange(of: partnerOpened) { _, _ in
                partnerPeek?.cancel()
                guard partnerPeeks, isEnabled else { return }
                partnerPeek = Task { await peek(teaches: false) }
            }
            .onChange(of: partnerPeeks && isEnabled) { _, welcome in
                if !welcome { partnerPeek?.cancel() }
            }
            .onChange(of: lessons) { _, _ in
                lessonTask?.cancel()
                lessonTask = Task { await teachSwipe() }
            }
            .onChange(of: peeks && isEnabled) { _, welcome in
                if !welcome, lessonTask != nil { endLesson() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if isMounted, !showsPeek { chatHasKeyboard = true }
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
                isEnabled: (draggingEdge == .right && steppedAside == nil) || showsPeek || opens,
                reach: showsPeek ? Self.peekWidth : CoupleChatEdgeSwipe.edgeWidth,
                onBegan: begin,
                onChanged: { position = .dragging(swipeStart + $0, from: .right) },
                onEnded: { end(projectedDistance: swipeStart + $0) }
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
            if showsPeek {
                peekStrip
            } else {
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
    }

    /// A moment after a screen that welcomes it settles, or the partner opens the chat, the
    /// chat's edge peeks in and goes back. A peek that `teaches` the swipe is one of the few
    /// `SwipeLessons` allows. The screen changing, or a sheet over it, ends the peek early. A
    /// tap or a swipe during the peek takes the chat from where it is.
    private func peek(teaches: Bool) async {
        guard isEnabled, chatContext.isAvailable, !reduceMotion, !isMounted,
              !teaches || (peeks && SwipeLessons[.justUs].peekIsDue(at: .now, calendar: .current))
        else { return }
        do { try await Task.sleep(for: teaches ? .seconds(1.6) : .milliseconds(300)) } catch { return }
        guard !isMounted, !PaeoniaAppWindow.isCovered else { return }
        if teaches { SwipeLessons[.justUs].peeked(at: .now) }
        showsPeek = true
        isMounted = true
        await Self.waitUntilMounted()
        if position == .hidden, !Task.isCancelled {
            withAnimation(slide) { position = .peeking }
            try? await Task.sleep(for: .seconds(1.4))
        }
        retractPeek()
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
        stopLesson()
        PaeoniaKeyboard.dismiss()
        swipeStart = position == .peeking ? Self.peekWidth : 0
        showsPeek = false
        isMounted = true
        position = .dragging(swipeStart, from: .right)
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

    private func watchingPeeks(_ view: some View) -> some View {
        view
            .task(id: peeks && isEnabled && chatContext.isAvailable && !reduceMotion) {
                await peek(teaches: true)
            }
            .onDisappear { stopPeeks() }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { stopPeeks() }
            }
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

    private var peekStrip: some View {
        CoupleChatPeekStrip(participants: chatContext.participants, width: Self.peekWidth)
            .onTapGesture { isPresented = true }
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 16)
            .overlay(alignment: .leading) {
                // Room left of the strip, with the hint ending a little before the strip's edge. It
                // spans the whole screen's height, as the strip does, so it centers on the avatar.
                Color.clear
                    .frame(width: Self.lessonHintRoom)
                    .overlay(alignment: .trailing) {
                        if let lessonHintStart {
                            CoupleChatSwipeHint(startedAt: lessonHintStart)
                                .padding(.trailing, PaeoniaSpacing.space8)
                                .transition(.opacity)
                        }
                    }
                    .offset(x: -Self.lessonHintRoom)
                    .ignoresSafeArea()
            }
            .modifier(PanelSlide(offset: offset, axis: .horizontal))
            .accessibilityHidden(true)
    }

    /// Takes the strip back and unmounts it, unless a swipe or a tap has taken it over.
    private func retractPeek() {
        guard position == .peeking || position == .hidden, showsPeek else { return }
        withAnimation(slide) {
            position = .hidden
        } completion: {
            guard position == .hidden else { return }
            isMounted = false
            showsPeek = false
        }
    }

    /// The first tap on the Just us button shows the swipe in the strip itself, so the person sees
    /// what to do and where. It springs in past its place, tugs inward three times as the arrows
    /// light up toward the middle of the screen, holds, and goes back. A tap or a swipe on the
    /// strip, or a second tap on the button, opens the chat from there (`begin`). If the strip
    /// can't show, the tap opens the chat.
    private func teachSwipe() async {
        guard isEnabled, chatContext.isAvailable, !reduceMotion, !isMounted, !PaeoniaAppWindow.isCovered else {
            isPresented = true
            return
        }
        SwipeLessons[.justUs].taught()
        showsPeek = true
        isMounted = true
        await Self.waitUntilMounted()
        guard !Task.isCancelled, position == .hidden else { return }
        withAnimation(PaeoniaMotion.illustrationEntrance) { position = .peeking }
        let pulsesStart = Date.now.addingTimeInterval(0.55)
        withAnimation(PaeoniaMotion.stateChange) { lessonHintStart = pulsesStart }
        do {
            try await Task.sleep(for: .milliseconds(550))
            for _ in 0..<CoupleChatSwipeHint.cycles {
                withAnimation(.easeInOut(duration: 0.5)) { lessonTug = Self.lessonTugDistance }
                try await Task.sleep(for: .milliseconds(500))
                withAnimation(PaeoniaMotion.squishRelease) { lessonTug = 0 }
                try await Task.sleep(for: .seconds(CoupleChatSwipeHint.cycle - 0.5))
            }
            try await Task.sleep(for: .seconds(2.2))
        } catch {
            return
        }
        endLesson()
    }

    private func stopPeeks() {
        partnerPeek?.cancel()
        partnerPeek = nil
        endLesson()
    }

    /// Stops the lesson and takes the strip back.
    private func endLesson() {
        stopLesson()
        retractPeek()
    }

    private func stopLesson() {
        lessonTask?.cancel()
        lessonTask = nil
        withAnimation(reduceMotion ? nil : PaeoniaMotion.buttonPress) { lessonHintStart = nil }
        lessonTug = 0
    }
}

/// The chat's left edge while it peeks in: the partner's face on the chat's background, so it
/// reads as the chat the swipe opens.
private struct CoupleChatPeekStrip: View {
    let participants: DailyChallengeParticipants
    /// How much of the strip shows.
    let width: CGFloat

    var body: some View {
        Color.paeoniaBackgroundPrimary
            .clipShape(.rect(topLeadingRadius: PaeoniaRadius.radius28, bottomLeadingRadius: PaeoniaRadius.radius28))
            .overlay(alignment: .leading) {
                PaeoniaCoupleAvatar(
                    mediaAssetID: participants.partnerProfilePhotoAssetID,
                    name: participants.partnerName,
                    tint: .paeoniaPartner,
                    size: 40,
                    isCurrentUser: false
                )
                .frame(width: width)
            }
            .ignoresSafeArea()
    }
}
