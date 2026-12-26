import SwiftUI

/// The cards under the map. Each card is one placed memory, newest first. Swiping moves
/// the selection, and the map follows. Tapping a card opens the memory.
struct MemoriesMapCarousel: View {
    let entries: [MemoryMapEntry]
    @Binding var selectedID: UUID?
    /// The opened screen zooms out of the tapped card. Nil keeps the plain push.
    let zoomNamespace: Namespace.ID?
    let width: CGFloat
    let maxCardHeight: CGFloat
    let onOpen: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: ScrollPosition
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        entries: [MemoryMapEntry], selectedID: Binding<UUID?>, zoomNamespace: Namespace.ID?,
        width: CGFloat, maxCardHeight: CGFloat, onOpen: @escaping (UUID) -> Void
    ) {
        self.entries = entries
        _selectedID = selectedID
        self.zoomNamespace = zoomNamespace
        self.width = width
        self.maxCardHeight = maxCardHeight
        self.onOpen = onOpen
        // A lazy stack hasn't measured distant cards at first layout. All cards
        // are the same width, so the exact offset is already known.
        let index = entries.firstIndex { $0.id == selectedID.wrappedValue } ?? 0
        _position = State(initialValue: ScrollPosition(x: CGFloat(index) * Self.step(in: width)))
    }

    static func step(in width: CGFloat) -> CGFloat {
        min(max(0, width - 4 * PaeoniaSpacing.space32), 420) + PaeoniaSpacing.space12
    }

    var body: some View {
        let step = Self.step(in: width)
        let cardWidth = step - PaeoniaSpacing.space12
        ScrollView(.horizontal) {
            LazyHStack(spacing: PaeoniaSpacing.space12) {
                ForEach(entries) { entry in
                    card(entry)
                        .frame(width: cardWidth)
                        .id(entry.id)
                }
            }
            .padding(.horizontal, (width - cardWidth) / 2)
        }
        .scrollTargetBehavior(MemoryCardSnap(step: step))
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        // A horizontal scroll view takes all the height it is offered.
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: entries.firstIndex { $0.id == selectedID }) { _, index in
            guard let index else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.panelSlide) {
                position.scrollTo(x: CGFloat(index) * step)
            }
        }
        .onScrollPhaseChange { old, phase, context in
            // Only a swipe selects a different memory. A window resize or a
            // programmatic scroll to a pin can also move past several cards.
            guard phase == .idle, old == .interacting || old == .decelerating else { return }
            let index = Int((context.geometry.contentOffset.x / step).rounded())
            guard entries.indices.contains(index), entries[index].id != selectedID else { return }
            PaeoniaHaptics.selection()
            selectedID = entries[index].id
        }
    }

    @ViewBuilder
    private func card(_ entry: MemoryMapEntry) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Let a long title scroll within the selected card. Leave the pins,
            // attribution and Show all control in the rest of the window.
            ViewThatFits(in: .vertical) {
                cardButton(entry).fixedSize(horizontal: false, vertical: true)
                ScrollView { cardButton(entry) }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: maxCardHeight)
            }
            .frame(maxHeight: maxCardHeight)
        } else {
            cardButton(entry)
        }
    }

    private func thumbnail(_ entry: MemoryMapEntry) -> some View {
        MemoryMapThumbnail(media: entry.photoAssetID.map(MediaReference.photo), context: entry.mediaContext, size: 56)
    }

    /// The title, then the place without its city (the map shows where it is), then
    /// the date. A Guess my spot round shows its place, then "From Guess my spot", then
    /// the date. Titles and places stay on one line at standard text sizes. At
    /// accessibility sizes they wrap and the photo moves above the text.
    private func cardButton(_ entry: MemoryMapEntry) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return Button {
            onOpen(entry.id)
        } label: {
            layout {
                thumbnail(entry)
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    Text(entry.title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(entry.kind == .memory ? entry.place.name : String(localized: .memoriesMapFromGuessMySpot))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaMemory)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    if let date = MemoryMapText.date(entry.memoryDate) {
                        Text(verbatim: date)
                            .monospacedDigit()
                            .font(PaeoniaTypography.caption)
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(PaeoniaSpacing.space12)
            .background {
                shape.fill(.paeoniaSurfacePrimary)
                    .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 8, y: 4)
            }
            .overlay { shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .zoomSource(entry.id, in: zoomNamespace, cornerRadius: PaeoniaRadius.standard)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(entry.kind == .guessMySpotRound ? .memoriesMapRoundCardHint : .memoriesMapCardHint))
    }
}

/// The side insets leave one full card between them. Centering any other
/// card takes an exact number of steps from the beginning of the strip.
private struct MemoryCardSnap: ScrollTargetBehavior {
    let step: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let end = max(context.contentSize.width - context.containerSize.width, 0)
        target.rect.origin.x = min(max(0, (target.rect.minX / step).rounded() * step), end)
    }
}

/// A memory's first photo or a story's photo or video in a small rounded tile, or the heart
/// tile without one.
struct MemoryMapThumbnail: View {
    let media: MediaReference?
    let context: MediaReadContext
    var size: CGFloat = 44
    @Environment(\.attachmentImageProvider) private var attachmentImageProvider

    var body: some View {
        Group {
            if let media {
                MemoryMediaImageView(
                    media: media.withoutDuration, context: context,
                    provider: attachmentImageProvider ?? MemoryMediaImageService.shared,
                    height: size,
                    cornerRadius: PaeoniaRadius.radius12,
                    allowsViewing: false
                )
            } else {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                    .fill(.paeoniaSurfaceSecondary)
                    .overlay {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.paeoniaMemory)
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum MemoryMapText {
    /// "14 Feb 2026 · Bryggen, Bergen", or "14 Feb 2026 · From Guess my spot" for a round.
    static func dateAndPlace(_ entry: MemoryMapEntry) -> String {
        let second = entry.kind == .guessMySpotRound
            ? String(localized: .memoriesMapFromGuessMySpot)
            : entry.place.nameAndCity
        return [date(entry.memoryDate), second].compactMap(\.self).joined(separator: " · ")
    }

    /// "3 memories", or "3 places" when Guess my spot rounds are among them.
    static func count(_ entries: [MemoryMapEntry]) -> String {
        let mixed = entries.contains { $0.kind == .guessMySpotRound }
        if entries.count == 1 {
            return String(localized: mixed ? .memoriesMapPlaceCountOne : .memoriesMapMemoryCountOne)
        }
        let count = entries.count.formatted()
        return String(localized: mixed ? .memoriesMapPlaceCount(count) : .memoriesMapMemoryCount(count))
    }

    static func date(_ memoryDate: String) -> String? {
        MemoryTimeline.parseLocalDate(memoryDate).map { $0.formatted(MemoryDateStyle.short) }
    }
}
