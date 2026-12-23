import SwiftUI

extension View {
    /// Shows the game's "How to play" cards the first time this phone opens the
    /// game, and again whenever `isPresented` turns on. Does nothing for a game
    /// without cards.
    func gameTutorial(_ tutorial: GameTutorial?, isPresented: Binding<Bool>) -> some View {
        modifier(GameTutorialPresenter(tutorial: tutorial, isPresented: isPresented))
    }
}

private struct GameTutorialPresenter: ViewModifier {
    let tutorial: GameTutorial?
    @Binding var isPresented: Bool

    @Environment(\.gameChatIsOpen) private var gameChatIsOpen
    @State private var hasInteracted = false

    func body(content: Content) -> some View {
        content
            .background {
                if !hasInteracted, let tutorial, !tutorial.hasBeenShown {
                    PaeoniaWindowTouches { down in
                        if down { hasInteracted = true }
                    }
                    .allowsHitTesting(false)
                }
            }
            .task(id: hasInteracted || gameChatIsOpen) {
                guard let tutorial, !tutorial.hasBeenShown else { return }
                // Going straight to chat or starting play leaves help in the menu.
                if hasInteracted || gameChatIsOpen {
                    tutorial.hasBeenShown = true
                    return
                }
                // Pushing a screen and presenting a sheet together can lose the sheet.
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard !hasInteracted, !gameChatIsOpen, !isPresented else { return }
                tutorial.hasBeenShown = true
                isPresented = true
            }
            .sheet(isPresented: $isPresented) {
                if let tutorial {
                    GameTutorialSheet(tutorial: tutorial)
                }
            }
    }
}

/// Swipeable cards, each with one picture and a short explanation. The button
/// under them goes to the next card, and on the last card closes the sheet.
struct GameTutorialSheet: View {
    let tutorial: GameTutorial

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pageHeight: CGFloat?
    @State private var sheetHeight: CGFloat = 0

    private var isLastPage: Bool { selection == tutorial.pages.count - 1 }
    private var detent: PresentationDetent {
        guard let pageHeight, sheetHeight > pageHeight, !dynamicTypeSize.isAccessibilitySize else { return .large }
        return .height(sheetHeight)
    }

    var body: some View {
        GeometryReader { proxy in
            cards(in: proxy)
        }
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
        .preferredColorScheme(.dark)
        .presentationDetents([detent])
        .presentationDragIndicator(.visible)
    }

    private func cards(in proxy: GeometryProxy) -> some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            TabView(selection: $selection) {
                ForEach(Array(tutorial.pages.enumerated()), id: \.element.id) { index, page in
                    pageView(page, in: proxy)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            // As tall as the tallest card, so the sheet hugs the cards. With
            // very large text the cards scroll instead.
            .frame(maxHeight: pageHeight)
            .background {
                ZStack {
                    ForEach(tutorial.pages) { pageContent($0, in: proxy) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            }

            Button(action: advance) {
                Text(isLastPage ? .gamesTutorialPlay : .gamesTutorialNext)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .accessibilityIdentifier("games.tutorial.next")
        }
        .padding(.top, PaeoniaSpacing.space32)
        .padding(.bottom, PaeoniaSpacing.space16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func pageView(_ page: GameTutorial.Page, in proxy: GeometryProxy) -> some View {
        ScrollView {
            pageContent(page, in: proxy)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    /// The hidden copy that sets the pages' height wraps its text at the same width as the page on screen,
    /// or a text that takes another line there runs into the page dots.
    private func pageContent(_ page: GameTutorial.Page, in proxy: GeometryProxy) -> some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            Image(page.image)
                .resizable()
                .accessibilityHidden(true)
                .scaledToFit()
                .frame(maxWidth: 320, maxHeight: 240)
                // Every card keeps the same slot, so the text stays put
                // between square boards and the wide Mind Meld cards.
                .frame(height: 240)

            VStack(spacing: PaeoniaSpacing.space8) {
                Text(page.title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(page.message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        // Room for the page dots, which sit about 27 points above the bottom
        // of the pages, plus a clear gap between them and the text.
        .padding(.bottom, PaeoniaSpacing.space40 + PaeoniaSpacing.space16)
        .paeoniaReadableWidth(in: proxy, maxWidth: PaeoniaSpacing.focusedContentWidth)
    }

    private func advance() {
        PaeoniaHaptics.gameContinued()
        guard !isLastPage else {
            dismiss()
            return
        }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.panelSlide) {
            selection += 1
        }
    }
}
