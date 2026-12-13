import SwiftUI

/// What a person can pick in Together on the call screen.
nonisolated enum CallTogetherChoice: CaseIterable, Sendable {
    case question
    case topic
    case drawing
    case game
    case memory
    /// The only way to send a heart in a call.
    case heart

    var title: LocalizedStringResource {
        switch self {
        case .question: .callsTogetherQuestion
        case .topic: .callsTogetherTopic
        case .drawing: .callsTogetherDrawing
        case .game: .callsTogetherGame
        case .memory: .callsTogetherMemory
        case .heart: .callsTogetherHeart
        }
    }

    var systemImage: String {
        switch self {
        case .question: "bubble.left.and.bubble.right.fill"
        case .topic: "text.bubble.fill"
        case .drawing: "pencil.and.outline"
        case .game: "gamecontroller.fill"
        case .memory: "photo.on.rectangle"
        case .heart: "heart.fill"
        }
    }

    var identifier: String {
        "calls.together.\(self)"
    }
}

extension View {
    /// The Together menu over the call screen while `isShown`: plum cards over the call that
    /// rise one after another from the bottom. A tap outside, or VoiceOver's escape, closes it. "Send a
    /// heart" sends one at each tap and leaves the menu open, so a few hearts in a row take a tap each,
    /// and VoiceOver says each went. Every other card closes the menu first, then the call
    /// shrinks to its bubble and `open` opens the question, the live round's topic picker, the drawing,
    /// the games or the memories in the app, because the call's window has no app environment. Today's
    /// question, the drawing and the games tell the partner at once. A round's question or a memory
    /// tells them as it opens in the app (`CallTogetherSharing`).
    /// The cards stand upright to the person on a phone held as `turn`, as the rest of the call does.
    func callTogetherMenu( // swiftlint:disable:this function_parameter_count
        isShown: Binding<Bool>, engine: any CallEngineActions, isUnderWay: Bool, turn: CallTurn,
        partnerName: String, open: @escaping (PresenceDestination) -> Void
    ) -> some View {
        modifier(CallTogetherPresenter(
            isShown: isShown, engine: engine, isUnderWay: isUnderWay, turn: turn, partnerName: partnerName,
            open: open))
    }
}

private struct CallTogetherPresenter: ViewModifier {
    @Binding var isShown: Bool
    let engine: any CallEngineActions
    let isUnderWay: Bool
    let turn: CallTurn
    let partnerName: String
    let open: (PresenceDestination) -> Void

    @Environment(\.callScreenPins.togetherShown) private var startsShown

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isShown)
            .accessibilityHidden(true, isEnabled: isShown)
            .overlay {
                if isShown {
                    CallTogetherMenu(isUnderWay: isUnderWay, turn: turn, sendHeart: { run(.heart) }) { choice in
                        isShown = false
                        if let choice { run(choice) }
                    }
                }
            }
            .onAppear { if startsShown { isShown = true } }
    }

    private func run(_ choice: CallTogetherChoice) {
        switch choice {
        case .heart:
            if engine.sendHeart() {
                AccessibilityNotification.Announcement(String(localized: .callsHeartSent(partnerName))).post()
            }
        case .question:
            engine.shareTogether(.question)
            open(.link(.dailyToday(coupleDayID: nil)))
        case .topic:
            open(.link(.topicRoundPicker))
        case .drawing:
            engine.shareTogether(.drawing)
            open(.place(.drawing))
        case .game:
            engine.shareTogether(.games)
            open(.link(.gamesHub))
        case .memory:
            open(.link(.memories))
        }
    }
}

/// The cards of Together: things to do with the partner during the call. The bottom card rises first
/// and the title last. Closing drops them all at once, then `close` runs with the card picked, or nil.
/// The cards stay off until the call is under way, because nothing reaches the partner before that.
/// On a phone held on its side the whole menu turns to stand upright to the person, and it scrolls
/// where large text makes the cards taller than the screen.
private struct CallTogetherMenu: View {
    let isUnderWay: Bool
    let turn: CallTurn
    let sendHeart: () -> Void
    let close: (CallTogetherChoice?) -> Void

    @State private var isOpen = false
    @State private var isScrolled = false
    @State private var closingTask: Task<Void, Never>?
    private var isClosing: Bool { closingTask != nil }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let choices = CallTogetherChoice.allCases
    private static let cornerRadius = PaeoniaRadius.radius24

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let screen = CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom)
            let seen = turn.asSeen(screen)
            menu(seen: seen, margins: margins(turned: turn.isSideways, insets: insets))
                .rotationEffect(turn.angle)
                .frame(width: screen.width, height: screen.height)
                .offset(x: -insets.leading, y: -insets.top)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { finish(nil) }
        .onAppear { isOpen = true }
        .onDisappear { closingTask?.cancel() }
    }

    /// The dimmed call and the cards, `seen` big as the person sees the screen.
    private func menu(seen: CGSize, margins: EdgeInsets) -> some View {
        ZStack {
            // The call stays visible above the menu.
            LinearGradient(
                colors: [.black.opacity(0.3), .black.opacity(0.55), .black.opacity(0.85)],
                startPoint: .top, endPoint: .bottom
            )
                .animation(PaeoniaMotion.buttonPress) { $0.opacity(isOpen ? 1 : 0) }
                .accessibilityHidden(true)
            cards
                .padding(.top, PaeoniaSpacing.space12)
                .background { menuBackground(bottom: margins.bottom) }
                .padding(margins)
                .frame(width: seen.width, height: seen.height, alignment: .bottom)
                .background {
                    // A tap beside the cards closes the menu. VoiceOver closes it with escape.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { finish(nil) }
                        .accessibilityHidden(true)
                }
        }
        .frame(width: seen.width, height: seen.height)
    }

    /// Keep the clock and avatar out of the gaps without blurring live video.
    private func menuBackground(bottom: CGFloat) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: PaeoniaRadius.standard, topTrailingRadius: PaeoniaRadius.standard
        )
        .fill(.paeoniaBackgroundSecondary)
        .padding(.bottom, -bottom)
        .allowsHitTesting(false)
        .animation(PaeoniaMotion.buttonPress) { $0.opacity(isOpen ? 1 : 0) }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            header
            // Keep Close above the list, even with large text on a sideways phone.
            PaeoniaFittingScroll {
                VStack(spacing: PaeoniaSpacing.space8) {
                    ForEach(Array(Self.choices.enumerated()), id: \.element) { index, choice in
                        card(choice)
                            .modifier(Rising(
                                isOpen: isOpen, rise: rise,
                                animation: animation(rank: Self.choices.count - 1 - index)))
                    }
                }
                .padding(.bottom, PaeoniaSpacing.space16)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 1
            } action: { _, scrolled in
                isScrolled = scrolled
            }
            .overlay(alignment: .top) {
                LinearGradient(colors: [.paeoniaBackgroundSecondary, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: PaeoniaSpacing.space32)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(PaeoniaMotion.buttonPress) { $0.opacity(isScrolled ? 1 : 0) }
            }
        }
        .paeoniaReadableWidth()
        .contentMargins(for: .container, edges: .horizontal)
    }

    private var header: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Text(.callsTogetherTitle)
                .font(PaeoniaTypography.illustratedTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { finish(nil) } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(PaeoniaCircularButtonStyle(isProminent: false, tint: .paeoniaTextPrimary))
            .accessibilityLabel(Text(.commonClose))
            .accessibilityIdentifier("calls.together.close")
        }
        .padding(.leading, PaeoniaSpacing.space16)
        .padding(.trailing, PaeoniaSpacing.space8)
        .modifier(Rising(isOpen: isOpen, rise: rise, animation: animation(rank: Self.choices.count)))
    }

    /// The safe area as the person sees it. Turned, the island or notch is on a side as seen and the home
    /// indicator on another, so every side keeps the largest inset.
    private func margins(turned: Bool, insets: EdgeInsets) -> EdgeInsets {
        guard turned else { return insets }
        let largest = max(insets.top, insets.bottom, insets.leading, insets.trailing)
        return EdgeInsets(top: largest, leading: largest, bottom: largest, trailing: largest)
    }

    private var rise: CGFloat {
        reduceMotion ? 0 : PaeoniaSpacing.space24
    }

    /// `rank` counts from the bottom card, so the cards rise bottom first.
    private func animation(rank: Int) -> Animation {
        if isClosing || reduceMotion { return PaeoniaMotion.buttonPress }
        return PaeoniaMotion.entrance(order: rank, reduceMotion: reduceMotion)
    }

    private func card(_ choice: CallTogetherChoice) -> some View {
        Button {
            guard !isClosing else { return }
            if choice == .heart { sendHeart() } else { finish(choice) }
        } label: {
            // Only a heart is sent here. Every other card opens a screen, so it has the chevron.
            PaeoniaDisclosureRow(
                title: choice.title, systemImage: choice.systemImage,
                accessory: choice == .heart ? nil : .navigation)
                .background { surface }
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(.paeoniaPressableCard)
        .opacity(isUnderWay ? 1 : 0.45)
        .disabled(!isUnderWay)
        .accessibilityIdentifier(choice.identifier)
    }

    /// An opaque surface avoids filtering the video under each card on every frame.
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return shape
            .fill(LinearGradient(
                colors: [Color.paeoniaSurfacePrimary, .paeoniaSurfaceSecondary],
                startPoint: .top, endPoint: .bottom
            ))
            .overlay { shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
            .allowsHitTesting(false)
    }

    private func finish(_ choice: CallTogetherChoice?) {
        guard !isClosing else { return }
        isOpen = false
        closingTask = Task {
            try? await Task.sleep(for: .seconds(PaeoniaMotion.motionFast))
            guard !Task.isCancelled else { return }
            close(choice)
        }
    }
}

/// Moves a card up into place and fades it in while `isOpen`, with its own animation.
private struct Rising: ViewModifier {
    let isOpen: Bool
    let rise: CGFloat
    let animation: Animation

    func body(content: Content) -> some View {
        content.animation(animation) {
            $0.opacity(isOpen ? 1 : 0)
                .offset(y: isOpen ? 0 : rise)
        }
    }
}
