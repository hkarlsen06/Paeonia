import SwiftUI
import UIKit

/// The month calendar of `UIDatePicker`, as tall as it needs to be at the width it gets.
///
/// SwiftUI's graphical `DatePicker` takes the height the calendar reports before its
/// first layout, which on some phones is for another width, and keeps it until a tap
/// lays the calendar out again. The calendar then shrinks under the finger. This one
/// measures the calendar at the width it is offered, every time.
struct GraphicalDatePicker: UIViewRepresentable {
    @Binding var selection: Date
    let latest: Date
    let label: LocalizedStringResource
    let tint: Color

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .inline
        picker.addTarget(context.coordinator, action: #selector(Coordinator.dateChanged(_:)), for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.selection = $selection
        picker.maximumDate = latest
        picker.tintColor = UIColor(tint)
        picker.accessibilityLabel = String(localized: label)
        if picker.date != selection {
            picker.setDate(selection, animated: context.transaction.animation != nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView picker: UIDatePicker, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else {
            return nil
        }
        let fitting = picker.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: fitting.height)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    final class Coordinator: NSObject {
        var selection: Binding<Date>

        init(selection: Binding<Date>) {
            self.selection = selection
        }

        @objc func dateChanged(_ picker: UIDatePicker) {
            selection.wrappedValue = picker.date
        }
    }
}
