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
        case .drawing: "pencil.tip.crop.circle.fill"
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
    /// The Together menu over the call screen while `isShown`: frosted glass cards over the call that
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
    @State private var isClosing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let choices = CallTogetherChoice.allCases
    private static let cornerRadius: CGFloat = 22
    private static let rise: CGFloat = 56
    private static let stagger: Double = 0.04
    private static let closeDuration: Double = 0.16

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
    }

    /// The dimmed call and the cards, `seen` big as the person sees the screen.
    private func menu(seen: CGSize, margins: EdgeInsets) -> some View {
        ZStack {
            // Darker toward the bottom, so the call's buttons under the cards don't show between them.
            LinearGradient(
                colors: [.black.opacity(0.3), .black.opacity(0.55), .black.opacity(0.85)],
                startPoint: .top, endPoint: .bottom
            )
                .opacity(isOpen ? 1 : 0)
                .animation(.easeOut(duration: PaeoniaMotion.motionDefault), value: isOpen)
                .accessibilityHidden(true)
            ScrollView {
                cards
                    .padding(margins)
                    .frame(width: seen.width, alignment: .bottom)
                    .frame(minHeight: seen.height, alignment: .bottom)
                    .background {
                        // A tap beside the cards closes the menu. VoiceOver closes it with escape.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { finish(nil) }
                            .accessibilityHidden(true)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.bottom)
            // The cards rise from below the bottom edge.
            .scrollClipDisabled()
        }
        .frame(width: seen.width, height: seen.height)
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.callsTogetherTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.white)
                .padding(.leading, PaeoniaSpacing.space4)
                .padding(.bottom, PaeoniaSpacing.space4)
                .accessibilityAddTraits(.isHeader)
                .modifier(Rising(isOpen: isOpen, rise: rise, animation: animation(rank: Self.choices.count)))
            ForEach(Array(Self.choices.enumerated()), id: \.element) { index, choice in
                card(choice)
                    .modifier(Rising(
                        isOpen: isOpen, rise: rise,
                        animation: animation(rank: Self.choices.count - 1 - index)))
            }
        }
        .paeoniaReadableWidth()
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.bottom, PaeoniaSpacing.space16)
    }

    /// The safe area as the person sees it. Turned, the island or notch is on a side as seen and the home
    /// indicator on another, so every side keeps the largest inset.
    private func margins(turned: Bool, insets: EdgeInsets) -> EdgeInsets {
        guard turned else { return insets }
        let largest = max(insets.top, insets.bottom, insets.leading, insets.trailing)
        return EdgeInsets(top: largest, leading: largest, bottom: largest, trailing: largest)
    }

    private var rise: CGFloat {
        reduceMotion ? 0 : Self.rise
    }

    /// `rank` counts from the bottom card, so the cards rise bottom first.
    private func animation(rank: Int) -> Animation {
        if isClosing { return .easeIn(duration: Self.closeDuration) }
        if reduceMotion { return .easeOut(duration: PaeoniaMotion.motionDefault) }
        return .spring(duration: 0.45, bounce: 0.2).delay(Double(rank) * Self.stagger)
    }

    private func card(_ choice: CallTogetherChoice) -> some View {
        Button {
            if choice == .heart { sendHeart() } else { finish(choice) }
        } label: {
            // Only a heart is sent here. Every other card opens a screen, so it has the chevron.
            PaeoniaDisclosureRow(
                title: choice.title, systemImage: choice.systemImage,
                accessory: choice == .heart ? nil : .navigation)
                .background { glass }
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(CallTogetherCardStyle())
        .disabled(!isUnderWay)
        .accessibilityIdentifier(choice.identifier)
    }

    /// Frosted glass: the call blurred through a thin material, a faint light from the top, and a
    /// hairline edge.
    private var glass: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return shape
            .fill(.ultraThinMaterial)
            .overlay {
                shape.fill(LinearGradient(
                    colors: [.white.opacity(0.14), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom))
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 16, y: 6)
    }

    private func finish(_ choice: CallTogetherChoice?) {
        guard !isClosing else { return }
        isClosing = true
        isOpen = false
        Task {
            try? await Task.sleep(for: .seconds(reduceMotion ? 0 : Self.closeDuration))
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
        content
            .opacity(isOpen ? 1 : 0)
            .offset(y: isOpen ? 0 : rise)
            .animation(animation, value: isOpen)
    }
}

/// A glass card shrinks a little and dims while pressed.
private struct CallTogetherCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(PaeoniaMotion.buttonPress, value: configuration.isPressed)
    }
}
