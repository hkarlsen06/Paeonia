import SwiftUI

/// The words of a memory without a photo, laid out as `MemoryDetailView` has them. `ink` is 1 on paper and 0 on the
/// memory's screen.
struct MemoryMomentWords: View {
    let memory: MemorySnapshot
    let ink: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(verbatim: day)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(color(.paeoniaMemory, .paeoniaPaperInkSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                title
            }
            if let note = memory.ownNote?.visibleBody {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                    Text(.memoriesDetailYourNote)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(color(.paeoniaTextSecondary, .paeoniaPaperInkSecondary))
                    Text(verbatim: note)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(color(.paeoniaTextPrimary, .paeoniaPaperInk))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var day: String {
        let day = memory.displayDate.formatted(MemoryDateStyle.long)
        return memory.place.map { "\(day) · \($0.nameAndCity)" } ?? day
    }

    private var title: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space8))
        return layout {
            if let title = memory.title?.trimmedNonEmpty {
                Text(verbatim: title)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(color(.paeoniaTextPrimary, .paeoniaPaperInk))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The room the reaction has beside or below the title.
            MemoryDetailView.reactionRoom
        }
    }

    private func color(_ screen: Color, _ paper: Color) -> Color { screen.mix(with: paper, by: ink) }
}
