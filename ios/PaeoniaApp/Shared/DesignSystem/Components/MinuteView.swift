import SwiftUI

/// Draws `content` with the current minute, and again when the next one starts.
///
/// Use it instead of `TimelineView(.everyMinute)` in a page with a navigation bar, outside its scroll view.
/// Started sideways on an iPad, such a timeline kept Us laying itself out until the next whole minute, with
/// the launch screen still up (measured on iOS 27.2).
package struct MinuteView<Content: View>: View {
    package let minute: TimeInterval
    @ViewBuilder package let content: (Date) -> Content

    /// `minute` is shorter only in tests, which can't wait for a real one.
    package init(minute: TimeInterval = 60, @ViewBuilder content: @escaping (Date) -> Content) {
        self.minute = minute
        self.content = content
    }

    @State private var lastDrawn = Date.distantPast

    package var body: some View {
        // The task needs a view to run on, also while `content` is empty and waits for a later minute.
        ZStack { content(max(lastDrawn, thisMinute)) }
            .task {
                while !Task.isCancelled {
                    // Before the wait, so that coming back from another tab shows this minute at once.
                    lastDrawn = thisMinute
                    try? await Task.sleep(for: .seconds((thisMinute + minute).timeIntervalSinceNow))
                }
            }
    }

    private var thisMinute: Date {
        let now = Date.now.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (now / minute).rounded(.down) * minute)
    }
}
