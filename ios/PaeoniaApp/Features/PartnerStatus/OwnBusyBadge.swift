import SwiftUI

/// "Busy" under this person's own portrait on the Us tab while they show as busy, the same bubble
/// the partner sees there, so nobody stays busy without knowing it. A tap opens a menu that says
/// until when, with "Show me as free". Nothing shows outside a couple's tabs, which own the status
/// model.
struct OwnBusyBadge: View {
    /// The bubble's height, 0 while it is gone, so the add-story pill can make room for it.
    var onBubbleHeight: (CGFloat) -> Void = { _ in }

    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?

    var body: some View {
        if let status {
            TimelineView(.everyMinute) { context in
                if let own = status.reading?.ownTalkStatus, own.isBusy(at: context.date) {
                    menu(status, until: own.busyUntil)
                }
            }
            // The timeline lives as long as the badge, so it reports 0 when the bubble goes.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onBubbleHeight($0) }
        }
    }

    private func menu(_ status: PartnerStatusModel, until: Date?) -> some View {
        let title = PartnerStatusText.ownBusy(until: until)
        return Menu {
            Section(title) {
                Button {
                    Task { await status.setBusy(nil) }
                } label: {
                    Label {
                        Text(.callsBusyShowFree)
                    } icon: {
                        // Filled because the person is busy now, like the call menu.
                        Image(systemName: "circle.fill")
                    }
                }
                .accessibilityIdentifier("home.ownBusy.off")
            }
        } label: {
            BusyBubble()
                .fixedSize()
                .contentShape(.rect.inset(by: -PaeoniaSpacing.space12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(.homeOwnStatusHint))
        .accessibilityIdentifier("home.ownBusy")
    }
}
