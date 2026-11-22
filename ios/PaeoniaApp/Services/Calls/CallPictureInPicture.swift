import AVKit
import SwiftUI
import UIKit

/// Keeps the call going in system Picture in Picture when the app goes to the background: the
/// partner's video, or their shared screen while they share it. While their phone has paused the
/// camera, the camera's last frame shows blurred with a pause symbol. While the partner shows no
/// video, the window shows their photo, as FaceTime does, so a voice call has a window too and a
/// camera the partner turns on shows at once. iOS lets an iPhone's camera run outside the app only
/// while the app is in Picture in Picture. Every content wears the partner's place badge, the way
/// the bubble does, and says in words where they are, that they type, or what they opened from
/// Together. Inside the app the floating bubble shows the call instead.
final class CallPictureInPicture {
    /// What the window shows.
    enum Content {
        case camera
        case screen
        /// The partner's photo with a camera-off symbol.
        case photo
    }

    private let contentController = AVPictureInPictureVideoCallViewController()
    private var controller: AVPictureInPictureController?
    /// The window's content. Showing another keeps the running Picture in Picture and its source,
    /// which a new source would end.
    private let cameraView: UIView
    private let screenView: UIView
    /// Over the video: the partner's photo while the window shows it, and their place badge.
    private let overlay = UIHostingController(rootView: CallPictureInPictureOverlay())
    /// Over the camera while it is paused. A UIKit view, because the window's content is UIKit.
    private let pauseCover = CallPictureInPicture.makePauseCover()
    private var isCameraPaused = false
    private var shown = Content.camera
    /// The upright size of each one's latest frame.
    private var videoSizes: [CallVideoSource: CGSize] = [:]
    /// Every view showing the partner's video or screen, such as the call screen's and the bubble's.
    private var partnerViews: [WeakView] = []
    /// Every view behind the partner's photo, which Picture in Picture starts from while it shows
    /// the photo.
    private var photoAnchors: [WeakView] = []
    /// The partner's video the person sees, which the system animates into Picture in Picture.
    private weak var sourceView: UIView?
    private var isEnabled = false
    private var resignObserver: (any NSObjectProtocol)?
    private var activeObserver: (any NSObjectProtocol)?
    private let restoreDelegate: RestoreDelegate

    /// `restored` runs when the person goes back to the app with Picture in Picture's own button,
    /// with what the window last said in words.
    init(
        partner: CallVideoFeed, partnerScreen: CallVideoFeed,
        restored: @escaping @MainActor (PresenceCallout?) -> Void
    ) {
        let overlay = overlay
        restoreDelegate = RestoreDelegate { restored(overlay.rootView.callout) }
        cameraView = partner.makeView()
        screenView = partnerScreen.makeView()
        screenView.isHidden = true
        let overlayView: UIView = overlay.view
        overlayView.backgroundColor = .clear
        contentController.addChild(overlay)
        for video in [cameraView, screenView, pauseCover, overlayView] {
            video.translatesAutoresizingMaskIntoConstraints = false
            contentController.view.addSubview(video)
            NSLayoutConstraint.activate([
                video.leadingAnchor.constraint(equalTo: contentController.view.leadingAnchor),
                video.trailingAnchor.constraint(equalTo: contentController.view.trailingAnchor),
                video.topAnchor.constraint(equalTo: contentController.view.topAnchor),
                video.bottomAnchor.constraint(equalTo: contentController.view.bottomAnchor),
            ])
        }
        overlay.didMove(toParent: contentController)
        // The call screen and the bubble swap with animations that end after the last change
        // to window membership, so just before the app leaves, a source that has left the screen
        // is replaced.
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(isLeaving: true) }
        }
        // Inside the app the bubble shows the call. iOS can leave Picture in Picture on screen when
        // the person comes back, next to the bubble, so it closes here.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let controller = self?.controller, controller.isPictureInPictureActive else { return }
                controller.stopPictureInPicture()
            }
        }
    }

    private static func makePauseCover() -> UIVisualEffectView {
        let cover = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        let pause = UIImageView(image: UIImage(
            systemName: "pause.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)))
        pause.tintColor = .white
        pause.translatesAutoresizingMaskIntoConstraints = false
        cover.contentView.addSubview(pause)
        NSLayoutConstraint.activate([
            pause.centerXAnchor.constraint(equalTo: cover.contentView.centerXAnchor),
            pause.centerYAnchor.constraint(equalTo: cover.contentView.centerYAnchor),
        ])
        cover.isHidden = true
        return cover
    }

    /// The upright size of the partner's frames, which Picture in Picture's window takes while it
    /// shows them.
    func setVideoSize(_ size: CGSize, of source: CallVideoSource) {
        videoSizes[source] = size
        contentController.preferredContentSize = contentSize
    }

    /// `showsCameraOff` adds a camera-off symbol under the photo in a call with video.
    func show(_ content: Content, showsCameraOff: Bool) {
        updateOverlay {
            $0.showsCameraOff = showsCameraOff
            $0.showsPhoto = content == .photo
        }
        guard content != shown else { return }
        shown = content
        cameraView.isHidden = content != .camera
        screenView.isHidden = content != .screen
        pauseCover.isHidden = !isCameraPaused || content != .camera
        contentController.preferredContentSize = contentSize
        update()
    }

    /// The shape of the video shown, or an upright phone's while the photo shows.
    private var contentSize: CGSize {
        switch shown {
        case .camera: videoSizes[.partner] ?? .zero
        case .screen: videoSizes[.partnerScreen] ?? .zero
        case .photo: CGSize(width: 720, height: 1_280)
        }
    }

    /// The partner's phone paused their camera, so its last frame shows blurred with a pause symbol
    /// while the camera is what the window shows.
    func setCameraPaused(_ paused: Bool) {
        isCameraPaused = paused
        pauseCover.isHidden = !paused || shown != .camera
    }

    /// A view behind the partner's photo on screen, with the photo it stands for.
    func trackPhoto(_ anchor: CallPictureInPictureAnchor, assetID: UUID?, name: String) {
        updateOverlay {
            $0.assetID = assetID
            $0.name = name
        }
        photoAnchors.removeAll { $0.view == nil }
        photoAnchors.append(WeakView(view: anchor))
        anchor.onWindowChange = { [weak self] in self?.update() }
    }

    /// Where the partner is in the app and what they do there.
    func setPresence(_ presence: CallPictureInPicturePresence) {
        updateOverlay { $0.follow(presence) }
    }

    /// The engine tells it on every change to the call, so only a change draws it again.
    private func updateOverlay(_ change: (inout CallPictureInPictureOverlay) -> Void) {
        var next = overlay.rootView
        change(&next)
        guard next != overlay.rootView else { return }
        overlay.rootView = next
    }

    /// Picture in Picture may start while the call is under way. The engine calls this on every
    /// change to the call, which also chooses the source again.
    func setEnabled(_ enabled: Bool) {
        if isEnabled, !enabled {
            // `stopPictureInPicture()` does nothing while the app is in the background, where
            // the window cannot animate back into the app. Releasing the controller stops it
            // there too, and `update()` makes a new one once Picture in Picture may start again.
            controller = nil
        }
        isEnabled = enabled
        update()
    }

    /// A new view showing the partner's video or screen. Its source follows the views on screen.
    func track(_ view: CallVideoLayerView) {
        partnerViews.removeAll { $0.view == nil }
        partnerViews.append(WeakView(view: view))
        view.onWindowChange = { [weak self] in self?.update() }
    }

    /// Points Picture in Picture at the partner's video the person sees, or at their photo while the
    /// window shows it. A view can stay in a window while another covers it, or while it fades or
    /// moves away, so being in a window is not enough.
    ///
    /// iOS starts Picture in Picture as the app leaves only from a controller made before, so
    /// `isLeaving` keeps the controller while its view is still on screen. A new one made then
    /// left the camera to stop outside the app (2026-11-17).
    private func update(isLeaving: Bool = false) {
        guard isEnabled, AVPictureInPictureController.isPictureInPictureSupported() else {
            controller?.canStartPictureInPictureAutomaticallyFromInline = false
            return
        }
        // Changing the source of a running Picture in Picture would end it.
        guard controller?.isPictureInPictureActive != true else { return }
        partnerViews.removeAll { $0.view == nil }
        photoAnchors.removeAll { $0.view == nil }
        let candidates = shown == .photo ? photoAnchors : partnerViews
        if isLeaving, controller != nil, let sourceView, Self.isVisible(sourceView),
           candidates.contains(where: { $0.view === sourceView }) {
            controller?.canStartPictureInPictureAutomaticallyFromInline = true
            return
        }
        guard let visible = candidates.compactMap(\.view).filter(Self.isVisible).max(by: {
            $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
        }) else {
            sourceView = nil
            controller?.canStartPictureInPictureAutomaticallyFromInline = false
            return
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        guard visible !== sourceView || controller == nil else { return }
        sourceView = visible
        // AVKit watches only the view a controller was made with. Given a new `contentSource`, it
        // never sees the new view as visible and Picture in Picture cannot start, so a new
        // controller takes over. The old one goes first, since both share `contentController`.
        controller = nil
        controller = AVPictureInPictureController(contentSource: .init(
            activeVideoCallSourceView: visible,
            contentViewController: contentController
        ))
        controller?.delegate = restoreDelegate
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    /// In a shown window, not hidden or transparent anywhere up to it, and at least partly on it.
    private static func isVisible(_ view: UIView) -> Bool {
        guard let window = view.window, !view.bounds.isEmpty else { return false }
        var alpha: CGFloat = 1
        var current: UIView? = view
        while let ancestor = current {
            guard !ancestor.isHidden else { return false }
            alpha *= ancestor.alpha
            current = ancestor.superview
        }
        return alpha > 0.01 && view.convert(view.bounds, to: window).intersects(window.bounds)
    }

    private struct WeakView {
        weak var view: UIView?
    }

    /// Hears the person tap Picture in Picture's button back to the app, which a return through the
    /// app switcher or the Home Screen does not count as.
    private final class RestoreDelegate: NSObject, AVPictureInPictureControllerDelegate {
        let restored: @MainActor () -> Void

        init(_ restored: @escaping @MainActor () -> Void) {
            self.restored = restored
        }

        func pictureInPictureController(
            _: AVPictureInPictureController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            MainActor.assumeIsolated { restored() }
            completionHandler(true)
        }
    }
}

/// A clear view behind the partner's photo on the call screen and in the bubble, which Picture in
/// Picture grows out of while it shows the photo.
final class CallPictureInPictureAnchor: UIView {
    var onWindowChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}

/// What Picture in Picture says about the partner: where they are in the app, the chat they type
/// in, and what they last opened from Together during the call. Nil fields say nothing.
nonisolated struct CallPictureInPicturePresence: Equatable, Sendable {
    var place: PresencePlace?
    var typing: ThreadChatSubject?
    var together: CallTogetherNotice?
}

/// What Picture in Picture draws over the video: the partner's photo on the call screen's colors
/// while they show no video, with a camera-off symbol in a call with video, and what it says about
/// the partner. Over the photo the badge sits on its corner with the words under it. Over a video it
/// is a badge in the corner that opens to say them, and closes again (`CallPictureInPicturePlace`).
struct CallPictureInPictureOverlay: View, Equatable {
    var assetID: UUID?
    var name = ""
    var showsPhoto = false
    var showsCameraOff = false
    private var presence = CallPictureInPicturePresence()
    /// What the partner opened from Together is newer than where they are. Moving somewhere else
    /// makes the place the news again.
    private var saysTogether = false

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            if showsPhoto {
                photo(size: side * 0.42)
                    .padding(.horizontal, side * 0.08)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { background }
            } else if let caption {
                CallPictureInPicturePlace(
                    caption: caption, staysOpen: presence.typing != nil, place: presence.place,
                    badgeScale: min(Self.badgeScale(side / 120), 1.3)
                )
                .padding(PaeoniaSpacing.space8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .accessibilityHidden(true)
    }

    /// The newest of what the partner does, which the window says instead of the place: typing for
    /// as long as it lasts, or what they opened from Together until they move.
    var callout: PresenceCallout? {
        if let chat = presence.typing { return .typing(chat) }
        return saysTogether ? presence.together.map(PresenceCallout.together) : nil
    }

    /// The callout, or else where the partner is. Nil while they are only here.
    private var caption: String? {
        if let callout { return callout.title }
        guard let place = presence.place, place != .here else { return nil }
        return String(localized: place.title)
    }

    mutating func follow(_ next: CallPictureInPicturePresence) {
        if next.together != presence.together {
            saysTogether = next.together != nil
        } else if next.place != presence.place {
            saysTogether = false
        }
        presence = next
    }

    /// The badge grows with the window, never smaller than on the partner's avatar.
    static func badgeScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), 1.8)
    }

    private func photo(size: CGFloat) -> some View {
        VStack(spacing: size * 0.14) {
            PaeoniaProfilePhotoAvatar(mediaAssetID: assetID, name: name, tint: .paeoniaPartnerTwo, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if let place = presence.place {
                        let scale = Self.badgeScale(size / 50)
                        PresencePlaceBadge(place: place, scale: scale).offset(x: 4 * scale, y: 4 * scale)
                    }
                }
            if let caption {
                Text(caption)
                    .font(.system(size: max(12, size * 0.17), weight: .semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            if showsCameraOff {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: size * 0.2, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerTwo, by: 0.34),
                Color.paeoniaBackgroundPrimary,
                Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerOne, by: 0.26),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// The partner's place badge over their video, which opens toward the middle to say what the window
/// says, such as "Playing Mind Meld", as the avatar's notice does, and closes to the badge after a few
/// seconds. It opens when Picture in Picture shows and each time the words change, and stays open
/// while `staysOpen`, as the avatar does while the partner types.
private struct CallPictureInPicturePlace: View {
    let caption: String
    let staysOpen: Bool
    let place: PresencePlace?
    let badgeScale: CGFloat

    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            if isOpen {
                // The window can be narrower than a game's name, so the words keep a small size
                // whatever the window's, and wrap instead of cutting off.
                Text(caption)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, PaeoniaSpacing.space8)
                    .padding(.trailing, hasBadge ? 0 : PaeoniaSpacing.space8)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .transition(.opacity)
            }
            if let place, hasBadge {
                PresencePlaceBadge(place: place, scale: badgeScale)
            }
        }
        .background(.paeoniaSurfacePrimary, in: RoundedRectangle(cornerRadius: 12 * badgeScale))
        .task(id: caption) {
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = true }
            guard !staysOpen else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth) { isOpen = false }
        }
    }

    /// "Here now" has no badge, so the words close to nothing.
    private var hasBadge: Bool {
        place.map { $0 != .here } ?? false
    }
}
