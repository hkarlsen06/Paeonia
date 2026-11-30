import SwiftUI

/// Which of Home's layouts the window has room for.
extension PairedHomeView {
    /// iPhone, which is portrait only, and a narrow iPad window, where the tab bar is at
    /// the bottom and the top row is free.
    var drawsOwnHeader: Bool {
        horizontalSizeClass != .regular
    }

    /// Portrait and split-screen iPads leave too little map beside a column of cards, so they
    /// keep the classic layout.
    var fitsMapLayout: Bool {
        drawsOwnHeader || (wideLayoutUnderSheet ?? isWideLayout)
    }

    /// How wide the column of cards beside the map is on a wide iPad. As wide as a phone,
    /// padding included, so the cards keep the phone's sizes. Nil on the phone, where the
    /// cards follow the map.
    var mapCardsColumnWidth: CGFloat? {
        drawsOwnHeader ? nil : 420
    }

    /// The map layout's bar. Beside the map, the navigation bar holds the mark and the buttons.
    @ViewBuilder
    func mapBarRow(_ place: AnyView?) -> some View {
        if drawsOwnHeader {
            markAndActionsRow(place: place)
        } else {
            placeAndStreak(place)
                .frame(maxWidth: .infinity)
        }
    }
}
