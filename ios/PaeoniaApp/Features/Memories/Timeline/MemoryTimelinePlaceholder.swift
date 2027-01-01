import SwiftUI

/// The shape of the timeline while the first read runs.
struct MemoryTimelinePlaceholder: View {
    let wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            if wide {
                PaeoniaAdaptiveGrid.memoryCards {
                    ForEach(0..<6, id: \.self) { _ in card }
                }
            } else {
                PaeoniaSkeletonLine(width: 108, height: PaeoniaSpacing.space16)
                    .paeoniaLabelInset()
                ForEach(0..<2, id: \.self) { _ in card }
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .paeoniaReadableWidth(wide ? PaeoniaSpacing.wideContentWidth : PaeoniaSpacing.readableContentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private var card: some View {
        PaeoniaCard {
            MemoryCardPreview {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    PaeoniaSkeletonLine(width: 80)
                    PaeoniaSkeletonLine(width: 140, height: PaeoniaSpacing.space20)
                    PaeoniaSkeletonLine(width: 160)
                    PaeoniaSkeletonLine(width: 108)
                }
            } picture: {
                RoundedRectangle(cornerRadius: PaeoniaRadius.inside, style: .continuous)
                    .fill(Color.paeoniaTextPrimary.paeoniaShade(.faint))
                    .aspectRatio(1, contentMode: .fit)
            }
        }
    }
}

extension PaeoniaAdaptiveGrid {
    static var memoryCards: Self {
        Self(minimumColumnWidth: 340, columnSpacing: PaeoniaSpacing.space16, rowSpacing: PaeoniaSpacing.space16)
    }
}
