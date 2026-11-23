import SwiftUI
import UIKit

/// The custom color: the system color well's ring, as big as the color dots, in
/// a cell that takes taps over its whole size and presents the system color
/// picker. A `UIColorWell` takes taps only inside its own bounds, and SwiftUI's
/// `ColorPicker` keeps it at 28 points whatever frame it gets.
struct DrawingCustomColorWell: UIViewRepresentable {
    let color: CGColor
    let isEnabled: Bool
    let onPick: (CGColor) -> Void
    /// The color the person picked, once the picker closes. Not called when
    /// they closed it without picking.
    let onFinish: (CGColor) -> Void

    func makeUIView(context: Context) -> DrawingCustomColorCell {
        DrawingCustomColorCell()
    }

    func updateUIView(_ cell: DrawingCustomColorCell, context: Context) {
        cell.onPick = onPick
        cell.onFinish = onFinish
        // A UIKit view does not follow SwiftUI's `disabled`, which the games set while a drawing finishes.
        cell.isEnabled = isEnabled && context.environment.isEnabled
        cell.show(color)
    }
}

final class DrawingCustomColorCell: UIControl, UIColorPickerViewControllerDelegate {
    var onPick: (CGColor) -> Void = { _ in }
    var onFinish: (CGColor) -> Void = { _ in }
    /// The last color picked since the picker opened. Dragging across the
    /// spectrum picks many, and only this one counts as the person's pick.
    private var pickedColor: CGColor?
    /// Only draws the ring and the current color.
    private let well = UIColorWell()

    override var isEnabled: Bool {
        didSet { accessibilityTraits = isEnabled ? .button : [.button, .notEnabled] }
    }

    init() {
        super.init(frame: .zero)
        well.isUserInteractionEnabled = false
        well.accessibilityElementsHidden = true
        addSubview(well)
        isAccessibilityElement = true
        accessibilityLabel = String(localized: .widgetDrawingColorCustom)
        accessibilityTraits = .button
        addAction(UIAction { [unowned self] _ in presentPicker() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ color: CGColor) {
        guard well.selectedColor?.cgColor != color else { return }
        well.selectedColor = UIColor(cgColor: color)
    }

    override var accessibilityValue: String? {
        get { well.selectedColor?.accessibilityName }
        set { super.accessibilityValue = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        presentPicker()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = WidgetDrawingColorControlsView.swatchSize
        well.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }

    /// The way `UIColorWell` presents it: a popover on iPad, a sheet on iPhone.
    private func presentPicker() {
        var responder: UIResponder? = self
        while let next = responder?.next, !(next is UIViewController) { responder = next }
        guard let presenter = responder?.next as? UIViewController, presenter.presentedViewController == nil else {
            return
        }
        let picker = UIColorPickerViewController()
        picker.title = String(localized: .widgetDrawingColorCustom)
        picker.supportsAlpha = false
        picker.selectedColor = well.selectedColor ?? .white
        picker.delegate = self
        pickedColor = nil
        picker.modalPresentationStyle = .popover
        if let popover = picker.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = bounds
            popover.adaptiveSheetPresentationController.detents = [.medium(), .large()]
            popover.adaptiveSheetPresentationController.prefersGrabberVisible = true
        }
        presenter.present(picker, animated: true)
    }

    func colorPickerViewController(
        _ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool
    ) {
        pickedColor = color.cgColor
        onPick(color.cgColor)
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        guard let pickedColor else { return }
        self.pickedColor = nil
        onFinish(pickedColor)
    }
}
