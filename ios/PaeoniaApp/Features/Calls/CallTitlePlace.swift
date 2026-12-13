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
            .buttonStyle(.paeoniaPressableRow)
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

/// The live video title shares its row with the shutter and call controls. Keep the
/// name on one line when the bar rotates and let a long press show it in full.
struct CallVideoTitle: View {
    let session: CallSession
    let partnerName: String
    let place: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            HStack(spacing: PaeoniaSpacing.space4) {
                Text(verbatim: partnerName)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.75)
                    .accessibilityShowsLargeContentViewer { Text(verbatim: partnerName) }
                if session.isPartnerMuted {
                    CallPartnerMutedSymbol(partnerName: partnerName)
                }
            }
            .alignmentGuide(.callTitleMiddle) { $0[.bottom] + PaeoniaSpacing.space2 / 2 }
            // Between the chevron and the bar's buttons a long status, such as "Reconnecting…", and a place don't fit
            // on one line, so the place goes under the status rather than wrap it and cut itself short.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space8) { videoStatus }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) { videoStatus }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calls.title")
        .transition(.opacity)
    }

    @ViewBuilder
    private var videoStatus: some View {
        CallStatusLine(
            phase: session.phase, direction: session.direction, isVideo: session.isVideo,
            font: PaeoniaTypography.caption, color: .paeoniaTextPrimary, isPaused: session.sleep.isAsleepHere)
        if let place {
            CallTitlePlace(content: place, open: openPlace)
                .transition(.opacity)
        }
    }
}
