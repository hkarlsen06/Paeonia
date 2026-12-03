import SwiftUI

/// Where the partner is, in the line with the call's timer under their name, while the call's controls show,
/// so no pill covers a picture or crowds the previews (the developer, 2026-12-01). It keeps the pill's symbol at
/// the line's size, and a tap on a place goes there, as the pill's does. While the controls hide, the pill
/// stays on the bottom edge instead (`CallOverlayChrome`).
struct CallTitlePlace: View {
    let content: PresencePlacePill.Content
    let open: (AppPlace) -> Void
    var font: Font = PaeoniaTypography.caption

    var body: some View {
        if case let .place(place, _) = content {
            Button { open(place) } label: {
                // A line of small text is far shorter than a finger, so the tap reaches above and below it to
                // 44 pt tall, and not sideways into the chevron.
                label
                    .padding(.vertical, 14)
                    .contentShape(.rect)
                    .padding(.vertical, -14)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(.presencePillAccessibilityHint))
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            icon
            Text(verbatim: content.title)
                .lineLimit(1)
        }
        .font(font.weight(.semibold))
        .foregroundStyle(.paeoniaTextPrimary)
    }

    @ViewBuilder
    private var icon: some View {
        switch content {
        case let .place(place, _):
            PresencePlaceIcon(place: place, side: 16)
        case .withYou:
            Image(systemName: "heart.fill")
                .foregroundStyle(.paeoniaPresence)
                .imageScale(.small)
                .accessibilityHidden(true)
        case .notInApp:
            EmptyView()
        }
    }
}
