import SwiftUI

/// A wide iPad: the map fills the screen, and the cards scroll in a column over its leading
/// side, as wide as a phone, so they keep the phone's sizes.
extension HomeMapLayout {
    func columnPage(_ couple: HomeMapCouple?, _ screen: HomeMapScreen, columnWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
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
                .homeMapCreditLine(isMapShown: creditsMap(couple), explorer: explorer)
                .allowsHitTesting(false)
                .padding(.leading, columnWidth)

            // The full-width scroll view can still exist while the map takes
            // its place. Address only this column when landing on the checklist.
            ScrollViewReader { proxy in
                cardsColumn(width: columnWidth, sideMargin: screen.sideMargin)
                    .environment(\.homeScrollProxy, proxy)
                    .environment(\.homeIsMapColumn, true)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: mapTiles.tiles)
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: reservesMapSpace)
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

    private func cardsColumn(width: CGFloat, sideMargin: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space16) {
                if !reservesMapSpace {
                    noMapNotice
                }
                Group {
                    sheet
                    footer
                }
                .padding(.horizontal, sideMargin)
            }
            .sharesHomeTileExtent()
            .padding(.vertical, PaeoniaSpacing.space16)
        }
        .frame(width: width)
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
        }
        .refreshable {
            await onRefresh()
        }
    }
}
