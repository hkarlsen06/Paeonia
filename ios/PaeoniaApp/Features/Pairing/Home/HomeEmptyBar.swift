import SwiftUI
import UIKit

extension View {
    /// Keeps the navigation bar, empty and out of the way, over a screen that draws its own header.
    ///
    /// Hiding it would make iOS slide the whole bar away with a screen that is swiped back to this
    /// one. That bar loses its margin as soon as the finger moves, so the back button jumps to the
    /// screen's edge. Between two screens with a bar, the button stays put and fades.
    func emptyNavigationBar(_ isEmpty: Bool) -> some View {
        // iOS hides a bar with nothing in it unless told to keep it.
        toolbarVisibility(isEmpty ? .visible : .automatic, for: .navigationBar)
            .toolbarBackgroundVisibility(isEmpty ? .hidden : .automatic, for: .navigationBar)
            .background { EmptyBar(isEmpty: isEmpty).accessibilityHidden(true) }
    }
}

/// Gives the bar's touches and its room at the top back to the screen under it.
private struct EmptyBar: UIViewControllerRepresentable {
    let isEmpty: Bool

    func makeUIViewController(context: Context) -> EmptyBarController { EmptyBarController() }

    func updateUIViewController(_ controller: EmptyBarController, context: Context) {
        controller.isEmpty = isEmpty
    }
}

private final class EmptyBarController: UIViewController {
    var isEmpty = false {
        didSet { if isEmpty != oldValue { apply() } }
    }
    private var isInFront = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        isInFront = true
        apply()
    }

    /// A pushed screen has buttons in the same bar.
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isInFront = false
        apply()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        apply()
    }

    /// Folding an iPhone Duo moves the bar from the top to the side a moment later. Now and then only a
    /// layout tells of it here, and the screen stayed drawn up under the notification card.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        apply()
    }

    private func apply() {
        guard let navigation = navigationController, let page else { return }
        navigation.navigationBar.isUserInteractionEnabled = !(isEmpty && isInFront)
        let bar = page.view.safeAreaInsets.top - page.additionalSafeAreaInsets.top
            - navigation.view.safeAreaInsets.top
        let top = isEmpty ? -max(0, bar) : 0
        if page.additionalSafeAreaInsets.top != top { page.additionalSafeAreaInsets.top = top }
    }

    /// The navigation's own child, whose safe area the bar pushes down.
    private var page: UIViewController? {
        var controller: UIViewController? = self
        while let parent = controller?.parent, parent !== navigationController { controller = parent }
        return controller?.parent == nil ? nil : controller
    }
}
