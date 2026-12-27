import SwiftUI
import UIKit

/// A month calendar where no day is picked until the person picks one, as tall as `UIDatePicker`'s
/// calendar at the width it gets. Going to another month or year lets go of the day, so the
/// picked day is always one the person can see. With `keepsDay` there is always a day, as on a form
/// that opens with one: looking at another month keeps it, and so does a second tap on it.
///
/// `UIDatePicker` and SwiftUI's `DatePicker` always have a day picked, so a screen that opens
/// with one would save today for someone who only taps Continue. SwiftUI's graphical
/// `DatePicker` also takes the height the calendar reports before its first layout, which on
/// some phones is for another width, so the calendar shrinks under the first tap. This one
/// measures at the width it is offered, every time.
package struct GraphicalDatePicker: UIViewRepresentable {
    @Binding package var selection: Date?
    package let latest: Date
    package let label: LocalizedStringResource
    package let tint: Color
    package let keepsDay: Bool

    package init(
        selection: Binding<Date?>, latest: Date, label: LocalizedStringResource, tint: Color, keepsDay: Bool = false
    ) {
        _selection = selection
        self.latest = latest
        self.label = label
        self.tint = tint
        self.keepsDay = keepsDay
    }

    package func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.calendar = context.coordinator.calendar
        view.wantsDateDecorations = false
        view.delegate = context.coordinator
        view.selectionBehavior = UICalendarSelectionSingleDate(delegate: context.coordinator)
        return view
    }

    package func updateUIView(_ view: UICalendarView, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selection
        view.tintColor = UIColor(tint)
        view.accessibilityLabel = String(localized: label)
        let lastDay = coordinator.calendar.startOfDay(for: latest)
        if view.availableDateRange.end != lastDay {
            view.availableDateRange = DateInterval(start: .distantPast, end: lastDay)
        }
        guard let days = view.selectionBehavior as? UICalendarSelectionSingleDate else { return }
        // A day after the last one shows as no day. The calendar crashes when it is asked for its month.
        let picked = selection.map { coordinator.calendar.startOfDay(for: $0) }.flatMap { $0 <= lastDay ? $0 : nil }
        if days.selectedDate.flatMap(coordinator.calendar.date(from:)) != picked {
            let day = picked.map { coordinator.calendar.dateComponents([.era, .year, .month, .day], from: $0) }
            days.setSelected(day, animated: false)
            if let day { view.visibleDateComponents = day }
        }
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UICalendarView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else {
            return nil
        }
        // `UICalendarView` asks for more height than it needs, and by a different amount on each phone.
        let fitting = context.coordinator.ruler.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: fitting.height)
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, keepsDay: keepsDay)
    }

    package final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        package var selection: Binding<Date?>
        package let calendar = Calendar.current
        let keepsDay: Bool
        /// Never on screen. It gives the height of the system's own calendar.
        let ruler: UIDatePicker = {
            let picker = UIDatePicker()
            picker.datePickerMode = .date
            picker.preferredDatePickerStyle = .inline
            return picker
        }()

        package init(selection: Binding<Date?>, keepsDay: Bool) {
            self.selection = selection
            self.keepsDay = keepsDay
        }

        package func dateSelection(
            _ days: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?
        ) {
            if keepsDay, dateComponents == nil, let picked = selection.wrappedValue {
                days.setSelected(
                    calendar.dateComponents([.era, .year, .month, .day], from: picked), animated: false
                )
                return
            }
            selection.wrappedValue = dateComponents.flatMap(calendar.date(from:))
        }

        package func calendarView(_ view: UICalendarView, didChangeVisibleDateComponentsFrom _: DateComponents) {
            guard !keepsDay,
                  let picked = selection.wrappedValue,
                  let shown = calendar.date(from: view.visibleDateComponents),
                  !calendar.isDate(picked, equalTo: shown, toGranularity: .month)
            else { return }
            selection.wrappedValue = nil
        }
    }
}
