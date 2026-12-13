import SwiftUI
import UIKit

extension MainTabView {
    var tabNavigation: some View {
        TabView(selection: tabViewSelection) {
            ForEach(tabs) { tab in
                Tab(value: tab) {
                    tabRoot(for: tab)
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                        .paeoniaBannerBottomEdge(at: .bottom, isActive: tab == selection.wrappedValue)
                        .modifier(TabBarPlacementReporter { tabBarPlacement = $0 })
                        .onGeometryChange(for: CGFloat.self) {
                            $0.frame(in: .global).maxY - $0.safeAreaInsets.bottom
                        } action: { bottom in
                            guard tab == .questions else { return }
                            gameChatReturn.layout.chatBottom = bottom
                        }
                } label: {
                    tabLabel(for: tab)
                }
                .badge(badgeCount(for: tab))
                .accessibilityIdentifier("mainTab.\(tab.rawValue)")
            }
        }
        // Us keeps the whole bar while scrolling, at the developer's request (2026-12-01).
        .tabBarMinimizeBehavior(keepsTabBarExpanded ? .never : .onScrollDown)
        .revealedAfterPassThrough(self)
        .paeoniaBanner(
            bannerCenter,
            onTap: actions.openWidgetDrawing
        )
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).maxY - $0.safeAreaInsets.bottom
        } action: { bottom in
            gameChatReturn.layout.containerBottom = bottom
        }
        .onDockedKeyboardChange { gameChatReturn.layout.isKeyboardDocked = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            gameChatReturn.layout.waitsForKeyboard = false
        }
        .onChange(of: selection.wrappedValue) { _, tab in
            gameChatTabChanged(to: tab)
            gameChatReturn.isPending = false
            gameChatReturn.layout.waitsForKeyboard = false
            gameChatReturn.layout.layoutReadyFrame = nil
        }
        .onChange(of: gameChatDestination?.id) { _, _ in
            gameChatReturn.isPending = false
            gameChatReturn.layout.waitsForKeyboard = false
            gameChatReturn.layout.layoutReadyFrame = nil
        }
        .overlay {
            if gameChatReturn.isPending {
                TimelineView(.animation) { context in
                    Color.clear.onChange(of: context.date, initial: true) { _, frame in
                        finishGameChatReturn(after: frame)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private var keepsTabBarExpanded: Bool {
        selection.wrappedValue == .us || reduceMotion || voiceOverEnabled || switchControlEnabled
    }

    private func finishGameChatReturn(after frame: Date) {
        guard gameChatReturn.isReady else {
            gameChatReturn.layout.layoutReadyFrame = nil
            return
        }
        guard let readyFrame = gameChatReturn.layout.layoutReadyFrame else {
            gameChatReturn.layout.layoutReadyFrame = frame
            return
        }
        guard frame != readyFrame else { return }
        gameChatReturn.isPending = false
        gameChatReturn.layout.layoutReadyFrame = nil
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { selection.wrappedValue = .games }
    }
}

/// SwiftUI tells only a tab's content where the tab bar sits, so each tab passes it up.
/// A tab that has no placement, such as one not on screen, leaves the last one in place.
private struct TabBarPlacementReporter: ViewModifier {
    let report: (TabBarPlacement) -> Void
    @Environment(\.tabBarPlacement) private var placement

    func body(content: Content) -> some View {
        content.onChange(of: placement, initial: true) { _, placement in
            if let placement { report(placement) }
        }
    }
}
