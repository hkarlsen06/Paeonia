import SwiftUI

/// Shared date formatting for memories. Formatted in UTC so the shown day matches the
/// couple-local `memoryDate` exactly, regardless of where the viewer currently is.
/// Use these with `formatted(_:)`, never `Text(_:format:)`: SwiftUI puts the phone's time zone in the
/// style, so anyone west of UTC would see the day before.
nonisolated enum MemoryDateStyle {
    private static let utc = TimeZone(identifier: "UTC") ?? .gmt
    static let short = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: utc)
    static let long = Date.FormatStyle(date: .long, time: .omitted, timeZone: utc)
    /// "October 2026", for the timeline's month headers.
    static let month = Date.FormatStyle(timeZone: utc, capitalizationContext: .beginningOfSentence)
        .month(.wide)
        .year()
}

nonisolated extension MemorySnapshot {
    /// The title is the memory's own day, as Kamera fills it in, so the page and the card leave out the date
    /// beside it. The partner may have written it in the app's other language.
    var isTitledWithItsDate: Bool {
        guard let title = title?.trimmedNonEmpty, title.contains(where: \.isNumber) else { return false }
        return [Locale.current, Locale(identifier: "nb_NO"), Locale(identifier: "en_US"), Locale(identifier: "en_GB")]
            .contains { displayDate.formatted(MemoryDateStyle.long.locale($0)) == title }
    }

    /// The small line above the title on the memory's page. Nil when the title already says it all.
    var dateAndPlace: String? {
        let parts = [isTitledWithItsDate ? nil : displayDate.formatted(MemoryDateStyle.long), place?.nameAndCity]
            .compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Memories and Our places share the same picture column. Long labels can use
/// the whole width without replacing the media view when text size changes.
struct MemoryCardPreview<Details: View, Picture: View>: View {
    @ViewBuilder let details: Details
    @ViewBuilder let picture: Picture
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static var pictureSide: CGFloat { 132 }

    var body: some View {
        let stacked = dynamicTypeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))

        layout {
            details.frame(maxWidth: .infinity, alignment: .leading)
            picture
                .frame(maxWidth: stacked ? .infinity : Self.pictureSide)
                .layoutPriority(1)
        }
    }
}

struct MemoryCardView: View {
    let record: MemoryRecord
    /// "Try again" on a memory with something the server refused. Nil on any other memory.
    var sendAgain: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ReactionStore.self) private var reactionStore: ReactionStore?

    var body: some View {
        PaeoniaCard {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                content
                    // Without it the stack offers the photo half the height when the mark is below, and it shrinks.
                    .layoutPriority(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: contentAccessibilityLabel))

                if cover == nil, !record.snapshot.isUnavailable {
                    StoredReactionBadge(target: reactionTarget)
                }
                if let sendAgain { MemoryNotSentMark(sendAgain: sendAgain) }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: PaeoniaRadius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var content: some View {
        if cover != nil {
            MemoryCardPreview { textContent } picture: { photo }
        } else {
            textContent
        }
    }

    private var textContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if !record.snapshot.isTitledWithItsDate {
                Text(record.snapshot.displayDate.formatted(MemoryDateStyle.short))
                    .font(PaeoniaTypography.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
            }

            title
            if let notePreview {
                Text(verbatim: notePreview)
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : noteLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let place = record.snapshot.place {
                Label {
                    Text(verbatim: place.shortName)
                } icon: {
                    Image(systemName: "mappin.and.ellipse")
                        .accessibilityHidden(true)
                }
                .font(PaeoniaTypography.caption.weight(.medium))
                .foregroundStyle(.paeoniaMemory)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private var title: some View {
        if record.snapshot.isUnavailable {
            Text(.memoriesUnavailableHere)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let title = record.snapshot.title?.trimmedNonEmpty {
            Text(verbatim: title)
                .font(PaeoniaTypography.illustratedTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var photo: some View {
        GeometryReader { geometry in
            MemoryMediaImageView(
                media: cover?.media, context: cover?.mediaContext ?? .init(.memory),
                height: geometry.size.width,
                cornerRadius: PaeoniaRadius.inside,
                allowsViewing: false
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
            StoredReactionBadge(target: reactionTarget, style: .photo)
                .padding(PaeoniaSpacing.space8)
        }
        .overlay(alignment: .topTrailing) {
            if media.count > 1 {
                Text("+\(media.count - 1)")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextPrimary)
                    .padding(.horizontal, PaeoniaSpacing.space8)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(Color.paeoniaShadow.paeoniaShade(.dense), in: Capsule())
                    .padding(PaeoniaSpacing.space8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.inside, style: .continuous))
        .accessibilityHidden(true)
    }

    private var contentAccessibilityLabel: String {
        let title = record.snapshot.isUnavailable
            ? String(localized: .memoriesUnavailableHere)
            : record.snapshot.title?.trimmedNonEmpty
        let date = record.snapshot.isTitledWithItsDate
            ? nil
            : record.snapshot.displayDate.formatted(MemoryDateStyle.short)
        var parts = [title, date].compactMap { $0 }
        if let preview = notePreview {
            parts.append(preview)
        }
        let videoCount = media.count { $0.isVideo }
        let photoCount = media.count - videoCount
        if photoCount > 0 {
            parts.append(photoCount == 1
                ? String(localized: .memoriesCardPhotoCountOne)
                : String(localized: .memoriesCardPhotoCount(photoCount.formatted())))
        }
        if videoCount > 0 {
            parts.append(videoCount == 1
                ? String(localized: .memoriesCardVideoCountOne)
                : String(localized: .memoriesCardVideoCount(videoCount.formatted())))
        }
        if let place = record.snapshot.place {
            parts.append(place.shortName)
        }
        // The photo, and the reactions on it, are hidden from VoiceOver.
        if cover != nil, let reactionStore {
            let reactions = reactionStore.reactions(on: reactionTarget)
            if !reactions.isEmpty {
                parts.append(ReactionBadge.spokenDescription(of: reactions, participants: reactionStore.participants))
            }
        }
        return parts.joined(separator: ", ")
    }

    private var reactionTarget: ReactionTarget {
        .memory(record.snapshot.memoryID)
    }

    private var media: [MemoryMediaSnapshot] {
        record.snapshot.visibleMedia
    }

    private var cover: MemoryMediaSnapshot? {
        record.snapshot.cover
    }

    /// The person's note, else the partner's, else what the memory's call left.
    private var notePreview: String? {
        writtenNote ?? record.snapshot.call?.summary()
    }

    /// A call's few short sentences show in full beside the photo, while a long note is cut short.
    private var noteLineLimit: Int {
        writtenNote == nil ? 5 : 3
    }

    private var writtenNote: String? {
        record.snapshot.ownNote?.visibleBody ?? record.snapshot.partnerNote?.visibleBody
    }
}
