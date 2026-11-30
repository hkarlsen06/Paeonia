import UIKit

/// A first drawing that went out, on the picture of a Home Screen: where it landed,
/// then, for someone without the widget, how to add it. One value for one screen, so
/// the picture stays while the how-to comes in around it. The owner keeps it in its
/// screen enum. A resume after an app kill opens it at the how-to, with no landing.
struct SentDrawing: Equatable {
    enum Stage: Equatable {
        case landed(next: AfterLanding)
        case widgetNudge
    }

    enum AfterLanding: Equatable {
        /// The widget is on the Home Screen, so Continue moves past the drawing.
        case moveOn
        case widgetNudge
    }

    /// What Continue on the landing does.
    enum Continuation: Equatable {
        case moveOn
        /// The same drawing at the how-to, on the same screen.
        case nudge(SentDrawing)
    }

    let image: UIImage
    let stage: Stage

    /// Just sent. `nudgeFollows` is false when the widget is on the Home Screen already.
    static func landed(_ image: UIImage, nudgeFollows: Bool) -> SentDrawing {
        SentDrawing(image: image, stage: .landed(next: nudgeFollows ? .widgetNudge : .moveOn))
    }

    /// The how-to on its own, for a drawing sent before an app kill.
    static func widgetNudge(_ image: UIImage) -> SentDrawing {
        SentDrawing(image: image, stage: .widgetNudge)
    }

    /// Nil once the how-to shows, so a second Continue does nothing.
    var continuation: Continuation? {
        guard case let .landed(next) = stage else {
            return nil
        }
        switch next {
        case .moveOn: return .moveOn
        case .widgetNudge: return .nudge(SentDrawing(image: image, stage: .widgetNudge))
        }
    }

    /// Steps known to follow this one, for the progress bar.
    var stepsAfter: Int {
        stage == .landed(next: .widgetNudge) ? 1 : 0
    }
}
