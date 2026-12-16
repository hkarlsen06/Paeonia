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

    static func update(_ overlay: CallOverlayModel) {
        if PaeoniaAppWindow.isCovered {
            overlay.presence.coverOpened(tuckingAt: overlay.spot.edge)
        } else {
            overlay.presence.coversClosed()
        }
    }

    /// The last cover over the app starts to close, and the avatar comes out as it goes. A sheet
    /// swiped down lets it out once the finger lets the sheet go.
    static func closing(_ notification: Notification, model: PartnerPresenceModel) {
        guard let closing = PaeoniaAppWindow.cover(in: notification),
              closing === PaeoniaAppWindow.rootViewController?.presentedViewController
        else { return }
        guard let swipe = closing.transitionCoordinator, swipe.isInteractive else {
            model.coversClosed()
            return
        }
        swipe.notifyWhenInteractionChanges { [model] context in
            if !context.isCancelled { model.coversClosed() }
        }
    }
}

extension View {
    func followingAvatarCovers(_ overlay: CallOverlayModel) -> some View {
        onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillOpen)) { notification in
            guard PaeoniaAppWindow.cover(in: notification) != nil else { return }
            overlay.presence.coverOpened(tuckingAt: overlay.spot.edge)
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillClose)) { notification in
            AppCovers.closing(notification, model: overlay.presence)
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverDidClose)) { _ in
            // The cover may still be up while this posts, so look once it is out.
            Task { AppCovers.update(overlay) }
        }
    }
}
