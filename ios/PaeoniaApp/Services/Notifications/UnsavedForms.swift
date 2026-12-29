import Foundation
import Observation

/// The forms on screen with words, pictures or a film that exist nowhere else. What a link opens can
/// close the form, so a link waits while one is open. It opens once the form is saved, discarded or
/// gone. `linksWait(while:)` marks a form.
///
/// `AppCovers.holdUnsavedWork` is another mark. It keeps a sheet open, and a call started outside the
/// app waits for it. This one holds back nothing but links.
@Observable
final class UnsavedForms {
    static let shared = UnsavedForms()

    /// Each form, and whether "Just us" covers it.
    private var open: [UUID: Bool] = [:]
    /// The forms the newest link waits for, also once "Just us" covers them.
    private var awaited: Set<UUID> = []
    @ObservationIgnored private var lastClosedAt: ContinuousClock.Instant?

    /// A link that comes now has to wait. A form under "Just us" holds back only a link that waited for
    /// it before, so what the person taps in that chat opens.
    var holdNewLinks: Bool { open.values.contains(false) }

    /// One closed just now, so its sheet may still be leaving the screen.
    var justClosed: Bool { lastClosedAt.map { .now - $0 < .seconds(1) } ?? false }

    /// `link` if it may open now. The link to the call screen never waits.
    func linkToOpen(_ link: PaeoniaDeepLink?) -> PaeoniaDeepLink? {
        guard let link else { return nil }
        if case .call = link { return link }
        return holdNewLinks || open.keys.contains(where: awaited.contains) ? nil : link
    }

    /// Call it for each link that comes, also the same one again.
    func linkCame() {
        awaited = Set(open.filter { !$0.value }.keys)
    }

    fileprivate func mark(_ id: UUID, isOpen: Bool, isCovered: Bool = false) {
        let state = isOpen ? isCovered : nil
        guard open[id] != state else { return }
        open[id] = state
        guard !isOpen else { return }
        awaited.remove(id)
        lastClosedAt = .now
    }
}

/// One form's mark. It counts only while the form is on screen, so no link waits for a form that is gone.
final class UnsavedForm {
    var isOnScreen = false { didSet { update() } }
    var isUnsaved = false { didSet { update() } }
    var isCovered = false { didSet { update() } }

    private let id = UUID()
    private let forms: UnsavedForms

    init(in forms: UnsavedForms = .shared) {
        self.forms = forms
    }

    /// For a form that goes without `onDisappear`.
    isolated deinit { forms.mark(id, isOpen: false) }

    private func update() {
        forms.mark(id, isOpen: isOnScreen && isUnsaved, isCovered: isCovered)
    }
}
