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
            layout {
                milestoneCard
                HomeWidgetCard(
                    coupleID: coupleID,
                    partnerName: partnerDisplayName?.trimmedNonEmpty,
                    onOpen: onOpenWidgetDrawing
                )
                // Beside the card's button, not inside it, so it opens the photo and not the drawing.
                .overlay(alignment: .topTrailing) {
                    WidgetPhotoHomeButton(action: onOpenWidgetPhoto)
                }
            }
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
            HStack {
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
        }
    }
}
