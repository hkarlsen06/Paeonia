import SwiftUI
import UIKit

/// The moment a new memory the person has just saved arrives on its own screen. The three styles take turns.
///
/// It is only decoration. The memory is saved and on its way before `play`, and its screen already lies open under
/// the form, so a touch ends it at once and leaves the screen as it is. A memory from the partner, an edit and a
/// failed save never come here.
@Observable
final class MemoryMoment {
    private(set) var run: MemoryMomentRun?

    @ObservationIgnored private let turns: MemoryMomentTurns
    @ObservationIgnored private var window: MemoryMomentWindow?
    /// The form that the page is a picture of, while it is hidden behind the picture.
    @ObservationIgnored private weak var hiddenForm: UIViewController?
    @ObservationIgnored private var beats: Task<Void, Never>?
    @ObservationIgnored private var haptic: PaeoniaHapticPlayback?

    init(turns: MemoryMomentTurns = MemoryMomentTurns()) {
        self.turns = turns
    }

    /// Decodes the first pictures of a memory that is about to be saved and builds the shaders the next moment needs,
    /// so nothing waits for them after Save. Nil when VoiceOver is on, and then no moment plays.
    func prepare(_ media: [MemoryDraftMedia]) async -> [UIImage]? {
        guard !UIAccessibility.isVoiceOverRunning else { return nil }
        if !UIAccessibility.isReduceMotionEnabled { await MemoryMomentShaders.build(for: turns.next) }
        var photos: [UIImage] = []
        for item in media.prefix(3) {
            // The ones behind the first show only an edge.
            let side = photos.isEmpty ? 2_048 : 1_024
            let photo = switch item.content {
            case let .photo(data), let .livePhoto(data, _):
                await MemoryImageDecoding.downsample(data, maxPixelSize: side)
            case let .video(video):
                await VideoPoster.image(for: video.fileURL, maxPixelSize: CGFloat(side))
            }
            guard let photo else { break }
            photos.append(photo)
        }
        return Task.isCancelled ? nil : photos
    }

    /// Changes the form at once. It is as it was before Save by the time `play` takes a picture of it.
    static func settle(_ form: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, form)
    }

    /// Opens a memory the person has just saved and closes its form, with a moment in between when there is one to
    /// see. Without one, as with VoiceOver on, the person feels that it was saved and the form closes as usual.
    /// - Parameters:
    ///   - photos: From `prepare`. Nil when they aren't ready, which nothing waits for.
    ///   - open: Opens the memory's screen under the form, and returns whether it did.
    ///   - close: Closes the form.
    func play(_ record: MemoryRecord?, photos: [UIImage]?, open: () -> Bool, close: @escaping () -> Void) {
        finish()
        let next = record.flatMap { record in photos.flatMap { makeRun(for: record.snapshot, photos: $0) } }
        let behind = next == nil ? nil : keepWhatIsBehind()
        // The memory's screen reads it on its first frame.
        run = next
        guard open(), let next else {
            run = nil
            behind?.removeFromSuperview()
            PaeoniaHaptics.memorySaved()
            close()
            return
        }
        cover(next)
        // A touch ends the waits, never the closing.
        beats = Task {
            // The picture of the form is over the form before that leaves.
            if next.formPicture != nil { try? await Task.sleep(for: .milliseconds(40)) }
            // The memory's screen lays itself out while the form still covers it, so nothing that moves drops a frame.
            try? await Task.sleep(for: .milliseconds(70))
            var transaction = Transaction()
            transaction.disablesAnimations = next.formPicture != nil
            if next.formPicture != nil, !Task.isCancelled { hideForm() }
            withTransaction(transaction) { close() }
            fadeOut(behind)
            // Past the frame that lets the form go. On a busy phone it takes long, and the start would be over by then.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            start(next)
        }
    }

    /// Ends the moment at once, with everything where it was going to be.
    func finish() {
        guard run != nil else { return }
        beats?.cancel()
        beats = nil
        haptic?.stop()
        haptic = nil
        run = nil
        showForm()
        let window = window
        self.window = nil
        window?.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.14) { window?.alpha = 0 } completion: { _ in window?.isHidden = true }
    }
}

private extension MemoryMoment {
    func start(_ run: MemoryMomentRun) {
        let start = Date.now
        run.start = start
        turns.played(run.style)
        let score = MemoryMomentScore(style: run.style, reduceMotion: run.reduceMotion)
        haptic = PaeoniaHaptics.memoryArrived(score.haptics)
        beats = Task {
            for beat in score.beats {
                try? await Task.sleep(for: .seconds(max(0, beat.at + start.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                switch beat.what {
                case .arrival: arrive(run)
                case .end: finish()
                }
            }
        }
    }

    func arrive(_ run: MemoryMomentRun) {
        // A print is exactly over the photo or the words by now, so it changes places with them at once.
        let fade: Animation? = if run.reduceMotion {
            PaeoniaMotion.easeOut(duration: 0.45)
        } else if run.style == .develop {
            PaeoniaMotion.easeOut(duration: 0.18)
        } else {
            nil
        }
        withAnimation(fade) { run.hasArrived = true }
    }

    /// Nil when nobody would see it, or the form can't be found or pictured.
    func makeRun(for memory: MemorySnapshot, photos: [UIImage]) -> MemoryMomentRun? {
        guard !UIAccessibility.isVoiceOverRunning, UIApplication.shared.applicationState == .active,
              let app = PaeoniaAppWindow.window, let form = Array(PaeoniaAppWindow.presentedControllers).last?.view,
              form.window === app else { return nil }
        let style = turns.next
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        // On an iPhone the whole screen is the page. On an iPad it is the form's own window.
        let isWhole = app.traitCollection.horizontalSizeClass != .regular
        let frame = isWhole ? app.bounds : form.convert(form.bounds, to: nil)
        var picture: MemoryMomentRun.Picture?
        if style == .page, !reduceMotion {
            guard let image = PaeoniaAppWindow.snapshot(of: frame, afterChanges: true) else { return nil }
            picture = MemoryMomentRun.Picture(image: Image(uiImage: image), corner: isWhole ? 3 : 38)
        }
        return MemoryMomentRun(
            memory: memory, style: style, reduceMotion: reduceMotion, photos: photos, formFrame: frame,
            formPicture: picture
        )
    }

    /// On an iPad the timeline shows on every side of the form, and the camera's picture shows above "Send to". A
    /// picture of it stays until the memory's screen is ready below it, and then fades.
    func keepWhatIsBehind() -> UIView? {
        guard let app = PaeoniaAppWindow.window, let form = Array(PaeoniaAppWindow.presentedControllers).last?.view,
              // A form as tall as the screen covers it all on an iPhone.
              app.traitCollection.horizontalSizeClass == .regular
              || form.convert(form.bounds, to: nil).minY > app.bounds.height * 0.12,
              let root = app.rootViewController?.view, let old = root.snapshotView(afterScreenUpdates: false)
        else { return nil }
        old.frame = root.bounds
        old.isUserInteractionEnabled = false
        root.addSubview(old)
        return old
    }

    /// An iPad slides the form away beside the page, whatever the transaction says.
    func hideForm() {
        hiddenForm = Array(PaeoniaAppWindow.presentedControllers).last
        hiddenForm?.presentationController?.presentedView?.isHidden = true
    }

    /// Only a form that stayed open, so it never lies over the app where nobody can see it.
    func showForm() {
        guard let form = hiddenForm else { return }
        hiddenForm = nil
        if !form.isBeingDismissed { form.presentationController?.presentedView?.isHidden = false }
    }

    func fadeOut(_ old: UIView?) {
        guard let old else { return }
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) { old.alpha = 0 } completion: { _ in
            old.removeFromSuperview()
        }
    }

    func cover(_ run: MemoryMomentRun) {
        guard let scene = PaeoniaAppWindow.window?.windowScene else { return }
        let window = MemoryMomentWindow(windowScene: scene)
        window.touchedBar = { [weak self] in
            guard run.leavesBarFree, run.start != nil else { return false }
            self?.finish()
            return true
        }
        let host = MemoryMomentController(rootView: MemoryMomentStage(run: run) { [weak self] in self?.finish() })
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        self.window = window
    }
}
