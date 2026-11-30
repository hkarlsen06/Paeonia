import SwiftUI

extension PairedHomeView {
    var milestoneAndWidget: some View {
        // One layout keeps the cards' identity, so a text size change doesn't
        // reset them or close the milestone sheet. In the wide iPad's columns the tiles
        // stack in one column like any other card, so the columns fill without gaps.
        let layout = if dynamicTypeSize.isAccessibilitySize || isWideLayout && !usesMapHeader {
            AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space16))
        } else {
            AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space16))
        }
        return layout {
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
