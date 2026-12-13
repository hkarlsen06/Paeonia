import PencilKit
import SwiftUI

/// Shows who can watch this canvas before the first stroke, separately from
/// the attribution of the drawing already on the widgets.
struct WidgetDrawingCanvasHeader: View {
    let viewModel: WidgetDrawingViewModel
    let partnerName: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        headerLayout {
            headerLeading
                .layoutPriority(1)

            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: PaeoniaSpacing.space8) }

            headerTrailing
        }
        .frame(minHeight: PaeoniaSpacing.space24)
        .padding(.horizontal, PaeoniaSpacing.space8)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(!viewModel.partnerSentWhileEditing && livePresenceText == nil
            && !viewModel.isShowingSavedAttribution && viewModel.live == nil)
    }

    private var headerLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
    }

    @ViewBuilder
    private var headerLeading: some View {
        if viewModel.partnerSentWhileEditing {
            Label {
                Text(.widgetDrawingPartnerSentShort(partnerName))
            } icon: {
                Image(systemName: "sparkles")
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaPartnerText)
        } else if let presence = livePresenceText {
            Label {
                Text(verbatim: presence)
            } icon: {
                Image(systemName: viewModel.live?.partnerActivity == .drawing ? "hand.draw" : "eye")
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaPartnerText)
        } else {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(verbatim: viewModel.isShowingSavedAttribution ? (viewModel.savedDrawingAuthorName ?? " ") : " ")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .accessibilityLabel(attributionLabel)
                    .accessibilityHidden(!viewModel.isShowingSavedAttribution)
                    .foregroundStyle(.paeoniaTextPrimary)
                if viewModel.isShowingSavedAttribution, let createdAt = viewModel.savedDrawingCreatedAt {
                    Text(verbatim: Self.attributionTimestamp(createdAt))
                        .font(PaeoniaTypography.caption)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
                if viewModel.isShowingSavedAttribution {
                    // What the partner reacted with, or what the user did to the partner's drawing.
                    WidgetDrawingReactionControl(
                        shownRevisionID: WidgetCanvasSyncService.lastSyncedRevisionID(),
                        part: .badge
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var headerTrailing: some View {
        if viewModel.live != nil {
            Menu {
                if viewModel.sharesLive {
                    Button(.widgetDrawingVisibilityStop, systemImage: "eye.slash") {
                        viewModel.setLiveSharing(false)
                    }
                } else {
                    Button(.widgetDrawingVisibilityShare(partnerName), systemImage: "eye") {
                        viewModel.setLiveSharing(true)
                    }
                }
            } label: {
                HStack(spacing: PaeoniaSpacing.space4) {
                    Image(systemName: viewModel.sharesLive ? "eye" : "lock")
                        .accessibilityHidden(true)
                    Text(viewModel.sharesLive
                        ? .widgetDrawingVisibilityLive(partnerName)
                        : .widgetDrawingVisibilityPrivate)
                    Image(systemName: "chevron.down")
                        .accessibilityHidden(true)
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
            }
            .tint(.paeoniaAccentPrimary)
            .accessibilityIdentifier("widgetDrawing.visibility")
        }
    }

    /// Whether the partner draws along or watches from their Us tab. The room says what their screen
    /// does, and `PartnerPlace` whether they are still there, since the room hears of a leave later.
    private var livePresenceText: String? {
        switch viewModel.live?.partnerActivity {
        case .drawing where PartnerPlace.shared.isAt(.drawing, roomSays: true):
            String(localized: .widgetDrawingLiveTogether(partnerName))
        case .watching where PartnerPlace.shared.isAt(.tab(.us), roomSays: true):
            String(localized: .widgetDrawingLiveWatching(partnerName))
        case .drawing, .watching, .away, .choosing, .result, .present, nil:
            // The widget canvas never meets the game-only roles.
            nil
        }
    }

    private var attributionLabel: Text {
        guard let author = viewModel.savedDrawingAuthorName,
              let createdAt = viewModel.savedDrawingCreatedAt else {
            return Text(verbatim: viewModel.savedDrawingAuthorName ?? "")
        }
        return Text(.widgetDrawingOnWidgetAccessibility(author, Self.attributionTimestamp(createdAt)))
    }

    /// Matches the widget's timestamp treatment: just the time today, otherwise
    /// the date.
    nonisolated private static func attributionTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
