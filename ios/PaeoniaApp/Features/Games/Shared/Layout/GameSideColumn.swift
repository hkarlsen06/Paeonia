import SwiftUI

extension EnvironmentValues {
    @Entry var isGameSideColumn = false
}

/// Centers the controls beside a board or drawing. If the column overflows,
/// short actions stay pinned and taller actions scroll with the rows.
struct GameSideColumn<Rows: View, Actions: View>: View {
    let height: CGFloat
    @ViewBuilder var rows: Rows
    @ViewBuilder var actions: Actions

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                PaeoniaFittingScroll { rows }
                    .partnerOverlayScrollContent()
                    // Test the room left for the rows. The actual scroll view
                    // can still shrink to fit a short column.
                    .frame(idealHeight: height * (1 - GameMetrics.maxPinnedShare))
                actions.partnerOverlayRegion(.avoid)
            }
            PaeoniaFittingScroll {
                VStack(spacing: 0) {
                    rows
                    actions
                }
            }
            .partnerOverlayScrollContent()
        }
        .environment(\.isGameSideColumn, true)
    }
}
