import SwiftUI

/// What a person can pick in Together on the call screen.
nonisolated enum CallTogetherChoice: CaseIterable, Sendable {
    case question
    case topic
    case drawing
    case game
    case memory
    /// For VoiceOver and Switch Control, which can't double-tap the partner.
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
    /// The Together sheet over the call screen while `isShown`. Each row closes the sheet first. Then a
    /// heart goes to the partner and VoiceOver says it went, or the call shrinks to its bubble and
    /// `open` opens the question, the live round's topic picker, the drawing, the games or the
    /// memories in the app, because the call's window has no app environment. Today's question tells
    /// the partner at once. A round's question or a memory tells them as it opens in the app
    /// (`CallTogetherSharing`), and games and the drawing through presence.
    func callTogetherSheet(
        isShown: Binding<Bool>, engine: any CallEngineActions, isUnderWay: Bool, partnerName: String,
        open: @escaping (PresenceDestination) -> Void
    ) -> some View {
        modifier(CallTogetherPresenter(
            isShown: isShown, engine: engine, isUnderWay: isUnderWay, partnerName: partnerName, open: open))
    }
}

private struct CallTogetherPresenter: ViewModifier {
    @Binding var isShown: Bool
    let engine: any CallEngineActions
    let isUnderWay: Bool
    let partnerName: String
    let open: (PresenceDestination) -> Void

    @Environment(\.callScreenPins.togetherShown) private var startsShown
    /// The row picked, which runs once the sheet has gone.
    @State private var chosen: CallTogetherChoice?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isShown, onDismiss: runChoice) {
                CallTogetherSheet(canSendHeart: isUnderWay) { choice in
                    chosen = choice
                    isShown = false
                }
            }
            .onAppear { if startsShown { isShown = true } }
    }

    private func runChoice() {
        guard let choice = chosen else { return }
        chosen = nil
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
            open(.drawing)
        case .game:
            open(.link(.gamesHub))
        case .memory:
            open(.link(.memories))
        }
    }
}

/// The rows of Together: things to do with the partner during the call.
private struct CallTogetherSheet: View {
    let canSendHeart: Bool
    let choose: (CallTogetherChoice) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                Text(.callsTogetherTitle)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                PaeoniaCard(padding: 0, surface: .raised) {
                    VStack(spacing: 0) {
                        ForEach(CallTogetherChoice.allCases, id: \.self) { choice in
                            if choice != CallTogetherChoice.allCases.first {
                                Divider()
                            }
                            row(choice)
                        }
                    }
                }
            }
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .padding(.top, PaeoniaSpacing.space24)
            .padding(.bottom, PaeoniaSpacing.space16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .paeoniaScreenBackground()
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func row(_ choice: CallTogetherChoice) -> some View {
        Button { choose(choice) } label: {
            PaeoniaDisclosureRow(title: choice.title, systemImage: choice.systemImage)
        }
        .buttonStyle(.plain)
        .disabled(choice == .heart && !canSendHeart)
        .accessibilityIdentifier(choice.identifier)
    }
}
