import CoreLocation
import SwiftUI

/// The last step: the day, on a full month, and a place if the person wants one.
struct NewMemoryDayStep: View {
    @Binding var draft: MemoryDraft
    let photoSpots: [CLLocationCoordinate2D]
    let photoPlaces: [MemoryPlace]
    let knownPlaces: [MemoryPlace]
    let isSaving: Bool
    let isSaved: Bool
    /// A photo or video picked for this draft still loads, so Save waits for it.
    let isLoadingMedia: Bool
    let retryDraft: (() -> Void)?
    let onSave: () -> Void

    var body: some View {
        NewMemoryPage(title: .memoriesNewDayTitle, retryDraft: retryDraft) {
            VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                calendar
                NewMemoryPlaceSection(
                    place: $draft.place, photoSpots: photoSpots, photoPlaces: photoPlaces, knownPlaces: knownPlaces
                )
            }
            .disabled(isSaving)
        } bar: {
            Button(action: onSave) { Text(.memoriesEditorSave) }
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isSaving || isLoadingMedia))
                .accessibilityIdentifier("memories.editor.save")
                // A new button once the memory is saved, so `MemoryMoment` never takes a picture of a half faded
                // spinner.
                .id(isSaved)
        }
    }

    private var calendar: some View {
        GraphicalDatePicker(
            selection: day,
            latest: Date(),
            label: .memoriesEditorDateLabel,
            tint: .paeoniaAccentPrimary,
            keepsDay: true
        )
        // The system draws a month 391 points wide at most. A wider calendar on an iPad shows days of
        // the months beside it.
        .frame(maxWidth: 390)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PaeoniaSpacing.space4)
        .padding(PaeoniaSpacing.space12)
        .background(
            .paeoniaSurfacePrimary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
        )
    }

    /// The calendar gives midnight. Noon stays on the same day when the draft is opened again a
    /// few time zones away.
    private var day: Binding<Date?> {
        Binding(
            get: { draft.day },
            set: { picked in
                guard let picked, let noon = MemoryTimeline.pickerDate(
                    forLocalDate: MemoryTimeline.localDateString(for: picked)
                ) else { return }
                PaeoniaHaptics.selection()
                draft.date = noon
                draft.isDateChosen = true
            }
        )
    }
}

/// Where the memory was made. The places the photos were taken at are one tap each, and the
/// search leads to every other place, the ones used before and the map.
private struct NewMemoryPlaceSection: View {
    @Binding var place: MemoryPlace?
    let photoSpots: [CLLocationCoordinate2D]
    let photoPlaces: [MemoryPlace]
    let knownPlaces: [MemoryPlace]

    @State private var isPicking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The chosen place when it isn't one of the photos' places, which mark their own choice.
    private var otherPlace: MemoryPlace? {
        guard let place, !photoPlaces.contains(where: { $0.isSameSpot(as: place) }) else { return nil }
        return place
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            header
                .paeoniaLabelInset(over: PaeoniaRadius.radius20)
            if !photoPlaces.isEmpty { choices }
            if let otherPlace {
                MemoryChosenPlaceRow(place: otherPlace, onChange: { isPicking = true }, onRemove: { place = nil })
            } else {
                searchButton
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: place)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: photoPlaces)
        .sheet(isPresented: $isPicking) {
            MemoryPlaceSheet(photoCoordinates: photoSpots, knownPlaces: knownPlaces, isChanging: place != nil) {
                place = $0
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                headerWords
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                headerWords
            }
        }
    }

    @ViewBuilder
    private var headerWords: some View {
        Text(.memoriesPlaceLabel)
            .font(PaeoniaTypography.sectionTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("memories.editor.place")
        if !photoPlaces.isEmpty {
            Text(.memoriesPlaceSectionPhotos)
                .font(.subheadline)
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    private var choices: some View {
        MemoryPlaceChoicesLayout(spacing: PaeoniaSpacing.space8) {
            ForEach(photoPlaces, id: \.self) { choice in
                let isChosen = place.map(choice.isSameSpot(as:)) ?? false
                Button {
                    PaeoniaHaptics.selection()
                    place = isChosen ? nil : choice
                } label: {
                    Text(choice.name)
                        .font(isChosen ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
                        .foregroundStyle(isChosen ? .paeoniaTextInverse : .paeoniaTextPrimary)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, PaeoniaSpacing.space16)
                        .padding(.vertical, PaeoniaSpacing.space8)
                        .background(
                            isChosen ? .paeoniaAccentPrimary : .paeoniaSurfacePrimary,
                            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
                        )
                        .paeoniaTapTarget()
                }
                .buttonStyle(.paeoniaPressableRow)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private var searchButton: some View {
        Button {
            isPicking = true
        } label: {
            Text(place == nil && photoPlaces.isEmpty ? .memoriesPlaceSearchPrompt : .memoriesPlaceSearchAnother)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight, alignment: .leading)
                .padding(.horizontal, PaeoniaSpacing.cardContentPadding)
                .background(
                    .paeoniaSurfacePrimary,
                    in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
                )
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("memories.editor.searchPlace")
    }
}

/// Lays the places out in rows, from the leading edge, and starts a new row when one is full.
private struct MemoryPlaceChoicesLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = frames(for: subviews, width: width)
        return CGSize(
            width: width.isFinite ? width : frames.map(\.maxX).max() ?? 0,
            height: frames.map(\.maxY).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (subview, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
            let start = subviews.layoutDirection == .rightToLeft ? bounds.maxX - frame.maxX : bounds.minX + frame.minX
            subview.place(
                at: CGPoint(x: start, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(for subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}
