import SwiftUI

/// The reactions on a whole screen's subject: the emoji row for the user, and what the
/// partner reacted with.
struct ReactionSection: View {
    let target: ReactionTarget
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: PaeoniaSpacing.space8) {
            ReactionPickerRow(target: target)
            PartnerReactionLine(target: target)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
    }
}
