import SwiftUI

/// A wide iPad: the map fills the screen, and the cards scroll in a column over its leading
/// side, as wide as a phone, so they keep the phone's sizes.
extension HomeMapLayout {
    func columnPage(_ couple: HomeMapCouple?, _ screen: HomeMapScreen, columnWidth: CGFloat) -> some View {
        // The map extends below the screen for the fade. What fills that stack ends below the screen too.
        let visibleHeight = max(0, screen.visibleBottom - screen.topInset)
        return ZStack(alignment: .topLeading) {
            top(couple, screen)
                // The map reaches the bottom of the screen, so the open map ends there.
                .frame(height: screen.visibleBottom + HomeMapMetrics.fadeHeight, alignment: .top)
                .homeMapGestures(explorer)
                // The map's points start at the top of the screen, as on the phone.
                .ignoresSafeArea(edges: .top)

            columnShade(width: columnWidth)

            topBar(couple)
                .padding(.leading, columnWidth)
                .padding(.top, PaeoniaSpacing.space8)

            Color.clear
                .frame(height: visibleHeight)
                .homeMapCreditLine(isMapShown: creditsMap(couple), explorer: explorer)
                .allowsHitTesting(false)
                .padding(.leading, columnWidth)

            // Address the card column directly when landing on the checklist.
            ScrollViewReader { proxy in
                cardsColumn(sideMargin: screen.sideMargin, bottomInset: screen.bottomInset)
                    // Taller, the last cards would be beyond a full scroll.
                    .frame(width: columnWidth, height: visibleHeight)
                    .environment(\.homeScrollProxy, proxy)
                    .environment(\.homeIsMapColumn, true)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: mapTiles.tiles)
    }

    /// Dims the map behind the cards, so they read as one column over a calm map.
    private func columnShade(width: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: .paeoniaBackgroundPrimary.paeoniaShade(.dense), location: 0),
                .init(color: .paeoniaBackgroundPrimary.paeoniaShade(.strong), location: 0.6),
                .init(color: .paeoniaBackgroundPrimary.opacity(0), location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: width + PaeoniaSpacing.space40)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cardsColumn(sideMargin: CGFloat, bottomInset: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space16) {
                if !reservesMapSpace {
                    noMapNotice(sideMargin: sideMargin)
                }
                Group {
                    sheet
                    tiles
                    footer
                }
                .homeCardInset()
                .padding(.horizontal, sideMargin)
            }
            .padding(.vertical, PaeoniaSpacing.space16)
        }
        .scrollIndicators(.hidden)
        // The bar's blur would stop in a hard line where the map starts, so the cards fade
        // out under the bar instead.
        .scrollEdgeEffectHidden(true, for: .top)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: PaeoniaSpacing.space16)
                Color.black
            }
            // The cards go on under the home indicator, down to the screen's edge.
            .padding(.bottom, -bottomInset)
        }
        .refreshable {
            await onRefresh()
        }
    }
}
