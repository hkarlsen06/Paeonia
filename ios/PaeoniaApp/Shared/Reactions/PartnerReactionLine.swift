import SwiftUI

/// "Robin reacted ❤️", for something the user made or shared. Nothing until the partner reacts,
/// and nothing where no `ReactionStore` is in the environment.
struct PartnerReactionLine: View {
    let target: ReactionTarget

    @Environment(ReactionStore.self) private var store: ReactionStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let store {
            let emoji = store.partnerReaction(on: target)
            Group {
                if let emoji {
                    Text(.reactionsPartner(store.participants.partnerName, emoji))
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, PaeoniaSpacing.space12)
                        .padding(.vertical, PaeoniaSpacing.space8)
                        .paeoniaGlassEffect(.regular, in: Capsule())
                        .clearsDeliveredReactions(on: target)
                        .transition(.paeoniaPop)
                }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: emoji)
        }
    }
}
