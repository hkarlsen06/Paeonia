import SwiftUI

/// The first and last day and the place of a visit being planned or edited.
struct VisitDraft: Equatable {
    var start: Date
    var end: Date
    var place: MemoryPlace?

    /// A new visit lasts four days. It starts today for the nearby prompt, otherwise two weeks out.
    init(visit: Visit?, startsToday: Bool = false, now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let defaultStart = startsToday ? today : calendar.date(byAdding: .day, value: 14, to: today) ?? today
        start = visit?.startDay(calendar: calendar) ?? defaultStart
        end = visit?.endDay(calendar: calendar) ?? calendar.date(byAdding: .day, value: 3, to: start) ?? start
        place = visit?.place
    }

    var isRangeValid: Bool {
        Calendar.current.startOfDay(for: end) >= Calendar.current.startOfDay(for: start)
    }
}

/// The dates and place of a visit, for the editor sheet and for planning the first visit on
/// the visit screen. A visit in the past is fine. A last day before the first can't be saved,
/// and the fields say why.
struct VisitDraftFields: View {
    @Binding var draft: VisitDraft
    /// The places of the couple's other visits, for "Places you've used".
    let knownPlaces: [MemoryPlace]
    /// The visit being edited was deleted by the partner, which the fields say instead.
    var isDeleted = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            datesSection
            MemoryPlaceField(place: $draft.place, media: [], knownPlaces: knownPlaces)
        }
    }

    /// The days the server accepts. The last day may still be before the first, which the
    /// fields explain, but not further after it than the longest visit.
    private var startRange: ClosedRange<Date> {
        let calendar = Calendar.current
        let earliest = Visit.earliestDay.startOfDay(in: calendar) ?? .distantPast
        return earliest...(Visit.latestDay.startOfDay(in: calendar) ?? .distantFuture)
    }

    private var endRange: ClosedRange<Date> {
        let longest = Calendar.current.date(byAdding: .day, value: Visit.maxDays - 1, to: draft.start) ?? draft.start
        return startRange.lowerBound...max(startRange.lowerBound, min(longest, startRange.upperBound))
    }

    private var datesSection: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            day(.visitEditorStart, selection: $draft.start, range: startRange)
                .accessibilityIdentifier("visit.editor.start")
                .onChange(of: draft.start) { old, new in
                    draft.end = Visit.end(draft.end, afterStartMovedFrom: old, to: new)
                }

            day(.visitEditorEnd, selection: $draft.end, range: endRange)
                .accessibilityIdentifier("visit.editor.end")

            if isDeleted {
                notice(.visitEditorDeleted)
            } else if !draft.isRangeValid {
                notice(.visitEditorRangeError)
                    .accessibilityIdentifier("visit.editor.rangeError")
            }
        }
        .font(PaeoniaTypography.body)
        .tint(.paeoniaAccentPrimary)
        // The notice fades in when the last day moves before the first, and out when it moves back.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: draft.isRangeValid)
    }

    private func day(
        _ label: LocalizedStringResource, selection: Binding<Date>, range: ClosedRange<Date>
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            Text(label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            DatePicker(selection: selection, in: range, displayedComponents: .date) {
                Text(label)
            }
            .labelsHidden()
        }
    }

    private func notice(_ text: LocalizedStringResource) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.circle")
        }
        .foregroundStyle(.paeoniaTextPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension CoupleVisits {
    /// The places of the couple's visits, for "Places you've used".
    var knownPlaces: [MemoryPlace] {
        visits.compactMap(\.place)
    }
}
