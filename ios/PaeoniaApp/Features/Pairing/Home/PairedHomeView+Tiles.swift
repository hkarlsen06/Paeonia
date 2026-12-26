import SwiftUI

extension PairedHomeView {
    var milestoneAndWidget: some View {
        // One layout keeps the cards' identity, so a text size change doesn't
        // reset them or close the milestone sheet.
        let layout = if dynamicTypeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space16))
        } else {
            AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space16))
        }
        return VStack(spacing: PaeoniaSpacing.space8) {
            // The line under each picture is wider than the picture, so the row starts
            // outside the other cards' edges and the pictures come in to them.
            layout {
                milestoneCard
                HomeWidgetCard(
                    coupleID: coupleID,
                    partnerName: partnerDisplayName?.trimmedNonEmpty,
                    onOpen: onOpenWidgetDrawing
                )
            }
            .padding(.horizontal, -HomeCardInset.width(dynamicTypeSize))
            HomeGiftReminder(drawBack: onOpenWidgetDrawing)
        }
    }

    private var milestoneCard: some View {
        MilestoneCountdownCard(
            startedOn: relationshipStartedOn,
            isSaving: milestoneIsSaving,
            isLoading: milestoneIsLoading,
            onSave: onSaveRelationshipStartedOn,
            coupleDates: coupleDates,
            names: coupleDateNames
        )
    }
}

/// Brings the cards on Us in from the screen's margins, so the calendar, the drawing and every
/// card end on the same lines, with the two pictures small and a wide gap between them.
struct HomeCardInset: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.padding(.horizontal, Self.width(dynamicTypeSize))
    }

    /// The largest text needs the whole width, and the two pictures sit under each other there.
    static func width(_ size: DynamicTypeSize) -> CGFloat {
        size.isAccessibilitySize ? 0 : PaeoniaSpacing.space20
    }
}

extension View {
    func homeCardInset() -> some View { modifier(HomeCardInset()) }
}

/// Only present when the recipient chose Reply later on their first day.
struct HomeDeferredGift {
    let review: () -> Void
    let dismiss: () -> Void
}

extension EnvironmentValues {
    @Entry var deferredGift: HomeDeferredGift?
}

private struct HomeGiftReminder: View {
    let drawBack: () -> Void
    @Environment(\.deferredGift) private var gift
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let gift {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space4))
                : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
            HStack(spacing: 0) {
                layout {
                    Button(action: gift.review) {
                        Label { Text(.homeGiftReview) } icon: { Image(systemName: "gift") }
                    }
                    .accessibilityIdentifier("home.gift.review")
                    Button(action: drawBack) {
                        Text(.onboardingFirstDayGiftDrawBackButton)
                    }
                    .accessibilityIdentifier("home.gift.drawBack")
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                Spacer(minLength: 0)
                Button(action: gift.dismiss) {
                    Image(systemName: "xmark")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableRow)
                .accessibilityLabel(Text(.homeGiftDismiss))
            }
            // The gift and the cross line up with the cards' edges, and their padding goes outside.
            .padding(.horizontal, -PaeoniaSpacing.space12)
        }
    }
}
