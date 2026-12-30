import AVFoundation
import Observation
import PhotosUI
import SwiftUI

/// The story composer's camera, shutter and chosen photo or video.
///
/// A tap on the shutter takes a photo. Holding it past `holdThreshold` records a video
/// until the finger lifts, `Story.maxVideoDurationMs` passes or the system interrupts the
/// camera. Sliding the finger to the lock keeps it recording without the finger, until a
/// tap on the shutter. A recorded or picked video is made ready for upload
/// (`VideoPreparation`) in `directory`, next to its original, and every file there is
/// deleted when the composer closes.
@Observable
final class StoryComposerModel {
    enum Shutter: Equatable {
        case idle
        /// The finger is down and has not been held long enough for a video.
        case pressed
        /// Only when there was no still to open the editor with.
        case takingPhoto
        /// Waiting for the answer to the microphone question.
        case startingVideo
        /// `isLocked` once the finger slid to the lock, and for VoiceOver's record action,
        /// so lifting the finger does not stop it.
        case recording(since: Date, isLocked: Bool)
    }

    /// What presses the shutter: a finger on the round button, or a button on the phone or AirPods.
    enum Presser {
        case finger
        case button
    }

    enum Media {
        /// The camera is still finishing the photo. The still is never sent or saved.
        case photoOnItsWay(still: UIImage)
        case photo(Data, preview: UIImage)
        case video(Video)

        /// What a destination posts. Nil before the photo is here.
        var post: StoryPostMedia? {
            switch self {
            case .photoOnItsWay: nil
            case let .photo(data, _): .photo(data)
            case let .video(video): .video(video.prepared)
            }
        }
    }

    /// A recorded or picked video made ready to share, with the original it was made from.
    struct Video {
        let prepared: PreparedVideo
        /// An edit makes the story's video again from the original, so the picture is not
        /// encoded a third time.
        let source: Recording

        var durationMs: Int { prepared.durationMs }
    }

    /// A camera recording or a picked video, the original a story's video is made from. A
    /// recording is the only copy.
    struct Recording {
        let fileURL: URL
        /// Taken when the recording ended or the pick started, so a privacy purge since then drops it.
        let ticket: VideoPreparation.Ticket
    }

    let camera: StoryCamera
    /// The viewfinder's live image, for the composer's whole life (see `PreviewView`).
    @ObservationIgnored let cameraPreview: StoryCameraPreview.PreviewView
    /// The one player for the chosen video's looping preview.
    let previewPlayer = StoryLoopingPlayer()
    private(set) var availability: StoryCamera.Availability = .unknown
    private(set) var shutter = Shutter.idle
    private(set) var media: Media?
    /// A picked photo or video is loading, or a video is being made ready.
    private(set) var isPreparing = false
    /// A recording that could not be made ready. It stays until the person tries again or
    /// deletes it, because nothing else holds the video.
    private(set) var failedRecording: Recording?
    /// The camera in use has a flashlight, which only the back camera has.
    private(set) var hasTorch = false
    private(set) var isTorchOn = false
    /// The zoom of the camera in use. Nil when it can't zoom.
    private(set) var zoom: CameraZoom?
    /// The preview shows live frames. Off from when the camera stops until its frames come back,
    /// because until then the preview holds the last frame, such as the photo just taken.
    private(set) var showsLivePreview = false
    /// The camera should run and shows nothing, also after it started over by itself.
    private(set) var hasNoPicture = false
    /// Counts the starts, so a frame that comes late never answers for a newer one.
    @ObservationIgnored private var cameraStart = 0
    @ObservationIgnored private var pictureWatch: Task<Void, Never>?
    /// The camera broke down and was started again, and no frame has come since.
    @ObservationIgnored private var hasRestartedBrokenCamera = false
    /// The picture behind the status bar, live or in the editor, is so bright that its text is dark.
    var wantsDarkStatusBar: Bool { statusBarContrast.wantsDarkText }
    private var statusBarContrast = StatusBarContrast()
    /// The words and description of a refused post the composer reopened, posted again unless
    /// the person changes them.
    var restoredCaption = ""
    var restoredAccessibilityText = ""
    /// Shows an error or a notice to the person.
    @ObservationIgnored var onMessage: (PaeoniaBannerContent) -> Void = { _ in }
    /// Says that a photo failed, or takes that away when the person makes something new.
    @ObservationIgnored var onPhotoFailed: (Bool) -> Void = { _ in }

    /// Whose press is running. Letting go of the other one ends nothing.
    @ObservationIgnored private var presser: Presser?
    /// The finger reached the lock before the video started, so the video starts locked.
    @ObservationIgnored private var locksWhenReady = false
    /// The question about the microphone is up, or about to be.
    @ObservationIgnored private var isAskingForMicrophone = false
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    /// The sound a held press gets ready before it knows photo or video. True once it is ready.
    @ObservationIgnored private var soundTask: Task<Bool, Never>?
    /// A new press must not start the microphone while the previous press is releasing it.
    @ObservationIgnored private var soundRelease: Task<Void, Never>?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    /// The photo the camera is taking. Cancelled once nobody waits for it.
    @ObservationIgnored private var photoTask: Task<Media?, Never>?
    /// A photo failed while the person was on another screen, so they hear of it when they are back.
    @ObservationIgnored private var hasUntoldFailure = false
    @ObservationIgnored private(set) var isAppActive = true
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var hasExplainedSilentVideo = false

    init() {
        let camera = StoryCamera(takesPhotos: true)
        self.camera = camera
        cameraPreview = StoryCameraPreview.PreviewView(camera: camera)
        camera.onFrames = { [weak self] in self?.framesCame(for: $0) }
        camera.onInterruption = { [weak self] in self?.cameraInterrupted($0) }
        camera.onTopBrightness = { [weak self] in self?.cameraMeasured($0) }
        camera.onTorchChange = { [weak self] in self?.torchChanged($0) }
    }

    /// A touch held this long is a video, not a photo.
    static let holdThreshold: Duration = .milliseconds(300)
    /// A touch held this long gets the sound ready for a video. A tap has lifted by then, so a
    /// photo never waits for the microphone to join and leave the camera, which added about
    /// 600 ms to each photo on an iPhone 18 Pro Max. A video starts about 60 ms later than
    /// when the sound got ready at the touch.
    static let soundThreshold: Duration = .milliseconds(150)

    /// Where every composer keeps recordings and prepared videos. Inside the outgoing media
    /// folder, so the privacy purge clears it too.
    private nonisolated static func baseDirectory() -> URL {
        PreparedVideo.outgoingMediaDirectoryURL().appendingPathComponent("stories", isDirectory: true)
    }

    /// Where a refused story's video waits for the composer that takes it, which deletes it.
    nonisolated static func draftDirectory() -> URL {
        baseDirectory().appendingPathComponent("drafts", isDirectory: true)
    }

    /// This composer's own folder. The camera tab can hold a video while a chat's camera opens
    /// and closes over it.
    let directory = StoryComposerModel.baseDirectory().appendingPathComponent(UUID().uuidString, isDirectory: true)
    /// The files of composers from before this launch go once.
    private static var hasClearedOldFiles = false

    /// The viewfinder dims while a video is made ready.
    var isDimmed: Bool {
        isPreparing || failedRecording != nil
    }

    /// Only Cancel may throw away what the composer holds: a photo or video, one being
    /// recorded or made ready, or a recording that failed.
    var holdsMedia: Bool {
        media != nil || shutter != .idle || isPreparing || failedRecording != nil
    }

    var isRecording: Bool {
        if case .recording = shutter { true } else { false }
    }

    var isRecordingLocked: Bool {
        if case .recording(_, isLocked: true) = shutter { true } else { false }
    }

    // MARK: - Lifecycle

    /// Clears files a closed or crashed composer left behind, then sets the camera up. It
    /// asks for the microphone here too, because the question would end the first hold on
    /// the shutter before it records.
    func open() async {
        if !Self.hasClearedOldFiles {
            Self.hasClearedOldFiles = true
            await Self.deleteFiles(in: Self.baseDirectory())
        }
        #if DEBUG
        if DeveloperCameraPicture.image != nil {
            availability = .ready
            hasTorch = true
            return
        }
        #endif
        availability = await camera.prepare()
        apply(await camera.currentControls())
        if availability == .ready, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
    }

    /// Stops everything and deletes every file this composer made. A shared story already
    /// copied its video into the queue's folder (`StoriesViewModel.post`).
    func close() {
        isClosed = true
        holdTask?.cancel()
        prepareTask?.cancel()
        photoTask?.cancel()
        releaseSound()
        camera.stopRecording()
        stopCamera()
        previewPlayer.stop()
        if case let .video(video) = media { Self.delete(video) }
        Task.detached { [directory] in await Self.deleteFiles(in: directory) }
    }

    /// The camera runs while the composer is open and the app is in front, also behind a photo
    /// or video in the editor, so the viewfinder is live the moment one is thrown away. It rests
    /// while a video is made ready, and the flashlight is on only in the viewfinder.
    func updateCamera(isAppActive: Bool) {
        self.isAppActive = isAppActive
        previewPlayer.isOnScreen = isAppActive
        if hasUntoldFailure, isAppActive {
            hasUntoldFailure = false
            onPhotoFailed(true)
        }
        guard isCameraArmed else {
            dropWaitingVideo()
            stopCamera()
            return
        }
        #if DEBUG
        if DeveloperCameraPicture.image != nil, !DeveloperCameraPicture.isBlack {
            showsLivePreview = true
            measureStandIn()
            return
        }
        #endif
        startCamera()
        if isTorchOn, !isViewfinderLive, !isPhotoOnItsWay {
            isTorchOn = false
            Task { _ = await camera.setTorch(false) }
        }
    }

    // MARK: - Media

    func loadPicked(_ item: PhotosPickerItem) {
        isPreparing = true
        stopCamera()
        if item.isVideo {
            let ticket = VideoPreparation.ticket()
            prepareTask = Task {
                var kept: URL?
                do {
                    let source = try await VideoPreparation.keep(item, in: directory, ticket: ticket)
                    kept = source
                    show(Video(
                        prepared: try await VideoPreparation.prepare(
                            source: source, into: directory, cap: .oneMinute, ticket: ticket,
                            keepsSource: .always
                        ),
                        source: Recording(fileURL: source, ticket: ticket)
                    ))
                } catch {
                    if let kept { try? FileManager.default.removeItem(at: kept) }
                    finishPreparing(failure: error)
                }
            }
        } else {
            prepareTask = Task { await showPhoto { try? await item.loadTransferable(type: Data.self) } }
        }
    }

    /// Prepares a failed recording again.
    func retryFailedRecording() {
        guard let recording = failedRecording else { return }
        failedRecording = nil
        prepareVideo(recording)
    }

    /// Deletes a failed recording and goes back to the viewfinder.
    func deleteFailedRecording() {
        guard let recording = failedRecording else { return }
        failedRecording = nil
        try? FileManager.default.removeItem(at: recording.fileURL)
        updateCamera(isAppActive: isAppActive)
    }

    /// Back to the viewfinder. A video's files are deleted, and a photo on its way is dropped.
    func removeMedia() {
        photoTask?.cancel()
        photoTask = nil
        if case let .video(video) = media {
            Self.delete(video)
        }
        previewPlayer.stop()
        media = nil
        statusBarContrast = StatusBarContrast()
        restoredCaption = ""
        restoredAccessibilityText = ""
        updateCamera(isAppActive: isAppActive)
    }

    /// The photo or video itself, once the camera is done with it. Nil when the photo failed.
    func finishedMedia() async -> Media? {
        guard isPhotoOnItsWay else { return media }
        return await photoTask?.value
    }

    private var isPhotoOnItsWay: Bool {
        if case .photoOnItsWay = media { true } else { false }
    }

    /// The shutter waits until the photo shows. A press before that took a photo with the resting camera,
    /// and when it failed the chosen photo went with it.
    func showPhoto(_ load: () async -> Data?) async {
        isPreparing = true
        let data = await load()
        var image: UIImage?
        if let data { image = await MemoryImageDecoding.downsample(data, maxPixelSize: StoryPhotoView.maxPixelSize) }
        isPreparing = false
        guard !isClosed else { return }
        if let data, let image {
            media = .photo(data, preview: image)
        } else {
            onMessage(.error(message: String(localized: .storiesErrorPhotoUnreadable)))
        }
        updateCamera(isAppActive: isAppActive)
    }

    /// Makes a recording ready to upload and keeps it as the video's original.
    /// `VideoPreparation` tries again when the app left during the work. A recording that
    /// still fails is kept for the person to try again or delete, unless it is too long or a
    /// privacy purge removed it.
    private func prepareVideo(_ recording: Recording) {
        isPreparing = true
        stopCamera()
        prepareTask = Task {
            do {
                show(Video(
                    prepared: try await VideoPreparation.prepare(
                        source: recording.fileURL, into: directory, cap: .oneMinute,
                        ticket: recording.ticket, keepsSource: .always
                    ),
                    source: recording
                ))
            } catch {
                let isKept = !isClosed && !(error is CancellationError) && error as? VideoTranscodeError != .tooLong
                guard !isKept else {
                    isPreparing = false
                    failedRecording = recording
                    return
                }
                try? FileManager.default.removeItem(at: recording.fileURL)
                finishPreparing(failure: error)
            }
        }
    }

    /// Shows a story the server refused, to post it again. A refused video is its own original.
    func restore(_ draft: StoryPostMedia, ifCurrent: () -> Bool) async -> Bool {
        guard ifCurrent(), !isClosed, !Task.isCancelled, !holdsMedia else { return false }
        switch draft {
        case let .photo(data):
            let image = await MemoryImageDecoding.downsample(data, maxPixelSize: StoryPhotoView.maxPixelSize)
            guard ifCurrent(), !isClosed, !Task.isCancelled, !holdsMedia else { return false }
            guard let image else {
                onMessage(.error(message: String(localized: .storiesErrorPhotoUnreadable)))
                return false
            }
            media = .photo(data, preview: image)
        case let .video(video):
            show(Video(prepared: video, source: Recording(fileURL: video.fileURL, ticket: VideoPreparation.ticket())))
        }
        return media != nil
    }

    private func show(_ video: Video) {
        guard !isClosed, !Task.isCancelled else {
            Self.delete(video)
            return
        }
        media = .video(video)
        previewPlayer.play(video.prepared.fileURL)
        finishPreparing(failure: nil)
    }

    private static func delete(_ video: Video) {
        try? FileManager.default.removeItem(at: video.prepared.fileURL)
        try? FileManager.default.removeItem(at: video.source.fileURL)
    }

    private func finishPreparing(failure: (any Error)?) {
        isPreparing = false
        guard !isClosed else { return }
        if let message = failure.flatMap({ VideoLengthCap.oneMinute.message(for: $0) }) {
            onMessage(.error(message: String(localized: message)))
        }
        updateCamera(isAppActive: isAppActive)
    }

    @concurrent
    private nonisolated static func deleteFiles(in directory: URL) async {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Shutter

extension StoryComposerModel {
    func pressBegan(by presser: Presser) {
        if isRecordingLocked {
            stopRecording()
            return
        }
        guard shutter == .idle, media == nil, !isPreparing, failedRecording == nil else { return }
        shutter = .pressed
        self.presser = presser
        locksWhenReady = false
        PaeoniaHaptics.preparePhoto()
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            soundTask = Task { [camera, soundRelease] in
                try? await Task.sleep(for: Self.soundThreshold)
                await soundRelease?.value
                guard !Task.isCancelled else { return false }
                await camera.prepareSound()
                return true
            }
        }
        holdTask = Task {
            try? await Task.sleep(for: Self.holdThreshold)
            guard !Task.isCancelled, shutter == .pressed else { return }
            await recordVideo()
        }
    }

    /// Letting go before the video has started takes a photo, also while the microphone is still
    /// getting ready, so a press always gives something. A finger that reached the lock gets its
    /// video as soon as the microphone is ready. An interruption releases the shutter and
    /// microphone without taking a photo.
    func pressEnded(by presser: Presser, cancelled: Bool) {
        guard presser == self.presser else { return }
        self.presser = nil
        switch shutter {
        case .pressed, .startingVideo:
            if locksWhenReady, !cancelled { return }
            holdTask?.cancel()
            shutter = .idle
            // Nobody meant a photo behind the question about the microphone.
            if !cancelled, !isAskingForMicrophone { takePhoto() }
            releaseSound()
        case .recording(_, isLocked: false):
            stopRecording()
        case .idle, .takingPhoto, .recording(_, isLocked: true):
            break
        }
    }

    /// The person left before the video they slid to the lock for had started, and no finger is there to end it.
    private func dropWaitingVideo() {
        guard presser == nil, locksWhenReady, shutter == .pressed || shutter == .startingVideo else { return }
        locksWhenReady = false
        holdTask?.cancel()
        shutter = .idle
        releaseSound()
    }

    /// Stops a press from getting the sound ready, or waits for the sound it got ready so the
    /// release comes after it.
    private func releaseSound() {
        guard let soundTask else { return }
        self.soundTask = nil
        soundTask.cancel()
        soundRelease = Task { [camera] in
            if await soundTask.value { camera.releaseSound() }
        }
    }

    /// The finger slid to the lock while a video records, or before it has started.
    func lockRecording() {
        switch shutter {
        case .recording(let since, isLocked: false):
            shutter = .recording(since: since, isLocked: true)
            PaeoniaHaptics.selection()
        case .pressed, .startingVideo:
            locksWhenReady = true
        case .idle, .takingPhoto, .recording(_, isLocked: true):
            break
        }
    }

    /// The haptic plays and the picture stands still at once, and the editor opens on that still. The
    /// photo takes its place when the camera is done with it.
    func takePhoto() {
        guard shutter == .idle, media == nil, !isPreparing, failedRecording == nil else { return }
        PaeoniaHaptics.photoTaken()
        onPhotoFailed(false)
        let photo = Task.immediate { await Self.photo(from: camera) }
        if let still = still() {
            cameraPreview.hold(still)
            media = .photoOnItsWay(still: still)
        } else {
            shutter = .takingPhoto
        }
        photoTask = Task {
            let photo = await photo.value
            guard !Task.isCancelled, !isClosed else { return nil }
            photoTask = nil
            shutter = .idle
            if let photo {
                media = photo
                updateCamera(isAppActive: isAppActive)
            } else {
                hasUntoldFailure = true
                removeMedia()
            }
            return photo
        }
    }

    private func still() -> UIImage? {
        #if DEBUG
        if let picture = DeveloperCameraPicture.image { return picture }
        #endif
        return showsLivePreview ? camera.still() : nil
    }

    private static func photo(from camera: StoryCamera) async -> Media? {
        #if DEBUG
        let data = if let picture = await DeveloperCameraPicture.taken() { picture } else { await camera.capture() }
        #else
        let data = await camera.capture()
        #endif
        guard let data, let picture = await MemoryImageDecoding.downsample(
            data, maxPixelSize: StoryPhotoView.maxPixelSize
        ) else { return nil }
        return .photo(data, preview: picture)
    }

    /// Records until `stopRecording()`. When the microphone question shows first, it records
    /// after the answer only if nothing ended the hold meanwhile, such as VoiceOver's record action.
    func recordVideo() async {
        guard shutter == .idle || shutter == .pressed, media == nil, failedRecording == nil else { return }
        // Without a finger on the shutter, such as VoiceOver's record action, nothing would end the hold.
        let isHeld = shutter == .pressed
        shutter = .startingVideo
        onPhotoFailed(false)
        // Keep the sound attached to the press until the recording takes ownership.
        let preparedSound = soundTask
        await soundRelease?.value
        let withSound = await microphoneForRecording()
        _ = await preparedSound?.value
        guard !Task.isCancelled, shutter == .startingVideo, !isClosed else { return }
        if withSound {
            await camera.joinWaitingMicrophone()
            guard !Task.isCancelled, shutter == .startingVideo, !isClosed else {
                // The press ended meanwhile, and may have let go of the sound before this got it.
                camera.releaseSound()
                return
            }
        }
        soundTask = nil
        shutter = .recording(since: .now, isLocked: !isHeld || locksWhenReady)
        locksWhenReady = false
        PaeoniaHaptics.selection()
        if withSound, PaeoniaAudioSession.isCallActive {
            // The call keeps the microphone (`StoryCamera.record`). Said each time, while there is time to stop.
            onMessage(.info(message: String(localized: .storiesComposerSilentInCall), systemImage: "mic.slash"))
        }
        let file = await camera.record(into: directory, withSound: withSound)
        shutter = .idle
        guard !isClosed else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        guard let file else {
            onMessage(.error(message: String(localized: .storiesErrorRecordingFailed)))
            return
        }
        PaeoniaHaptics.selection()
        prepareVideo(Recording(fileURL: file, ticket: VideoPreparation.ticket()))
    }

    func stopRecording() {
        camera.stopRecording()
    }

    /// Whether the next video records sound, after asking when the person has not answered yet.
    private func microphoneForRecording() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            isAskingForMicrophone = true
            defer { isAskingForMicrophone = false }
            if await AVCaptureDevice.requestAccess(for: .audio) { return true }
        default:
            break
        }
        if !hasExplainedSilentVideo {
            hasExplainedSilentVideo = true
            onMessage(.info(message: String(localized: .storiesComposerNoMicrophone), systemImage: "mic.slash"))
        }
        return false
    }
}

// MARK: - Camera and flashlight

extension StoryComposerModel {
    /// Not while a video records. The other camera starts at 1×.
    func flipCamera() async {
        guard shutter == .idle else { return }
        isTorchOn = false
        apply(await camera.flip())
    }

    /// Also while a video records. `factor` counts the way `CameraZoom` does.
    func setZoom(_ factor: Double) {
        guard var zoom else { return }
        zoom.factor = zoom.clamped(factor)
        self.zoom = zoom
        camera.setZoom(zoom.factor)
    }

    /// Focuses and exposes for the spot under `point` in the viewfinder's own coordinates.
    func focus(at point: CGPoint) {
        camera.focus(at: cameraPreview.previewLayer.captureDevicePointConverted(fromLayerPoint: point))
    }

    private func apply(_ controls: StoryCamera.Controls) {
        hasTorch = controls.hasTorch
        zoom = controls.zoom
    }

    /// The phone turned the flashlight off itself.
    private func torchChanged(_ isOn: Bool) {
        isTorchOn = isOn && isViewfinderLive
    }

    func toggleTorch() async {
        let isOn = await camera.setTorch(!isTorchOn)
        // The camera may have stopped meanwhile, which turned the flashlight off.
        isTorchOn = isOn && isViewfinderLive
    }

    /// The camera's frame just now, or nil when it has not been told where the status bar is. A
    /// flip or a turn moves that, so each frame answers for the next.
    private func cameraMeasured(_ brightness: Double?) {
        guard isViewfinderLive, showsLivePreview else { return }
        camera.setTopRegion(cameraPreview.statusBarRegion)
        if let brightness { measured(brightness) }
    }

    /// Changes the model only when the text does, because views read it.
    private func measured(_ brightness: Double) {
        var contrast = statusBarContrast
        contrast.measured(brightness)
        if contrast != statusBarContrast { statusBarContrast = contrast }
    }

    /// The editor's picture, which holds still, so one measurement decides.
    func editorMeasured(_ brightness: Double) {
        var contrast = StatusBarContrast()
        contrast.measured(brightness)
        if contrast != statusBarContrast { statusBarContrast = contrast }
    }

    #if DEBUG
    private func measureStandIn() {
        guard media == nil, let picture = DeveloperCameraPicture.image?.cgImage,
              let screen = PaeoniaAppWindow.window?.bounds.size, let strip = StatusBarText.frame
        else { return }
        // It fills the viewfinder, as the camera's picture does.
        let scale = max(screen.width / CGFloat(picture.width), screen.height / CGFloat(picture.height))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        let place = CGRect(
            x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2,
            width: size.width, height: size.height
        )
        if let brightness = PictureBrightness.of(picture, at: place, visible: place, strip: strip) {
            measured(brightness)
        }
    }
    #endif

    private var isCameraArmed: Bool {
        !isClosed && !isPreparing && failedRecording == nil && availability == .ready && isAppActive
    }

    private var isViewfinderLive: Bool {
        isCameraArmed && media == nil
    }

    /// A camera that shows no picture for `longestBlack` says so instead of staying black.
    private func startCamera() {
        cameraStart += 1
        camera.start(cameraStart)
        watchForPicture()
    }

    private func watchForPicture() {
        guard !showsLivePreview, pictureWatch == nil else { return }
        pictureWatch = Task {
            try? await Task.sleep(for: Self.longestBlack)
            guard !Task.isCancelled else { return }
            hasNoPicture = true
        }
    }

    /// Long enough for the camera to start over once by itself.
    private static let longestBlack: Duration = .seconds(4)

    private func framesCame(for start: Int) {
        guard start == cameraStart, isCameraArmed else { return }
        endPictureWatch()
        hasRestartedBrokenCamera = false
        showsLivePreview = true
    }

    private func endPictureWatch() {
        pictureWatch?.cancel()
        pictureWatch = nil
        hasNoPicture = false
    }

    /// Nothing starts while iOS has the camera, and a broken camera starts again only once until a
    /// frame has come. Otherwise each start could end in the next interruption, on and on.
    private func cameraInterrupted(_ interruption: StoryCamera.Interruption) {
        #if DEBUG
        // A simulator's camera is always broken, and the picture stands in for it.
        if DeveloperCameraPicture.image != nil, !DeveloperCameraPicture.isBlack { return }
        #endif
        guard isCameraArmed else { return }
        if interruption != .givenBack { showsLivePreview = false }
        switch interruption {
        case .givenBack:
            startCamera()
        case .broken where !hasRestartedBrokenCamera:
            hasRestartedBrokenCamera = true
            startCamera()
        case .taken, .broken:
            watchForPicture()
        }
    }

    /// The person asks for the camera again after `hasNoPicture`.
    func retryCamera() {
        hasRestartedBrokenCamera = false
        stopCamera()
        updateCamera(isAppActive: isAppActive)
    }

    /// The flashlight goes off with the camera.
    private func stopCamera() {
        endPictureWatch()
        showsLivePreview = false
        isTorchOn = false
        camera.stop()
    }
}
