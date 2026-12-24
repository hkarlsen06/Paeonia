import SwiftUI

/// Draws `content` with the current time, and again at each of `dates`, for a view that looks
/// different from then on.
///
/// Use it instead of `TimelineView(.explicit(dates))`. That one draws with the first date at once,
/// even while it is in the future, and never draws again for the last one (measured on iOS 27.2).
package struct DatedView<Content: View>: View {
    package let dates: [Date]
    @ViewBuilder package let content: (Date) -> Content

    package init(dates: [Date], @ViewBuilder content: @escaping (Date) -> Content) {
        self.dates = dates
        self.content = content
    }

    @State private var lastDrawn = Date.distantPast

    package var body: some View {
        content(max(lastDrawn, .now))
            .task(id: dates) {
                for date in dates.sorted() where date > .now {
                    try? await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
                    guard !Task.isCancelled else { return }
                    lastDrawn = max(date, .now)
                }
            }
    }
}
