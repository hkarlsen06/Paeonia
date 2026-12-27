import SwiftUI

/// Which of Home's layouts the window has room for.
extension PairedHomeView {
    /// iPhone, which is portrait only, and a narrow iPad window, where the tab bar is at
    /// the bottom and the top row is free.
    var drawsOwnHeader: Bool {
        horizontalSizeClass != .regular
    }

    /// How wide the column of cards beside the map is on a wide iPad. As wide as a phone,
    /// padding included, so the cards keep the phone's sizes. Nil on the phone, where the
    /// cards follow the map.
    var mapCardsColumnWidth: CGFloat? {
        drawsOwnHeader ? nil : 420
    }

    /// On an upright iPad today's question is as big as the phone's gets with room to spare. The
    /// cards around it are almost twice as wide as a phone's.
    var classicQuestionRoom: DailyPromptRoom {
        DailyPromptRoom(scale: drawsOwnHeader || dynamicTypeSize > .xxLarge ? 1 : 1.2)
    }

    /// On a wide iPad, the navigation bar holds the streak and actions above the map.
    @ViewBuilder
    func mapBarRow(_ place: AnyView?) -> some View {
        if drawsOwnHeader {
            actionsRow(place: place)
        } else {
            ZStack { place }
                .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
                .frame(maxWidth: .infinity)
        }
    }
}
