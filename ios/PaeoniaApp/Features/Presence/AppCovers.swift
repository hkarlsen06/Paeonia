import SwiftUI
import UIKit

/// The sheets and covers over the app's screens, in the app's own window.
@MainActor
enum AppCovers {
    /// One of them holds unsaved work or a save in progress, which `interactiveDismissDisabled`
    /// marks, so it must stay open. SwiftUI answers that through the presentation's delegate and
    /// leaves `isModalInPresentation` false, so both are asked.
    static var holdUnsavedWork: Bool {
        PaeoniaAppWindow.presentedControllers.contains { controller in
            if controller.isModalInPresentation { return true }
            guard let presentation = controller.presentationController else { return false }
            return presentation.delegate?.presentationControllerShouldDismiss?(presentation) == false
        }
    }

    /// Closes all of them, then runs `then`. It runs at once when none is up, and never while one
    /// holds unsaved work.
    /// Returns false when a sheet with unsaved work keeps everything open, and `then` never runs.
    @discardableResult
    static func close(then: @escaping @MainActor () -> Void) -> Bool {
        guard let root = PaeoniaAppWindow.rootViewController, root.presentedViewController != nil else {
            then()
            return true
        }
        guard !holdUnsavedWork else { return false }
        root.dismiss(animated: true, completion: then)
        return true
    }
}
