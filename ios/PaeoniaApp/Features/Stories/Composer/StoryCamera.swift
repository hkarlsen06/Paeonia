import AVFoundation
import os

/// The camera behind the story composer's viewfinder. It takes photos and records videos
/// of up to `Story.maxVideoDurationMs`. The capture session runs on its own queue,
/// because starting and stopping it blocks for a noticeable moment.
///
/// The microphone joins the session only while a finger is on the shutter or a video
/// records, so the camera never holds it (or the orange dot) while the person only looks.
/// The app sets the audio session itself through `DailyVoiceAudioSession`, which leaves a
/// running call alone.
nonisolated final class StoryCamera: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "no.paeonia.story-camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    /// Nil for a camera that only records.
    private let frameOutput: AVCaptureVideoDataOutput?
    /// The camera's latest frame, for `still()`. Nil while the camera is off or switching.
    let latestFrame = OSAllocatedUnfairLock<Frame?>(uncheckedState: nil)
    /// Told on the main actor a few times a second how bright the frame is behind the status bar, or
    /// nil before `setTopRegion(_:)`. Set it before the camera starts.
    @MainActor var onTopBrightness: (Double?) -> Void = { _ in }
    /// Told on the main actor when the flashlight goes on or off without `setTorch(_:)`, such as when
    /// the phone gets too hot for it. Set it before the camera starts.
    @MainActor var onTorchChange: (Bool) -> Void = { _ in }
    /// Told on the main actor when the first frame has come after `start()`. Set it before the camera
    /// starts.
    @MainActor var onFrames: (_ start: Int) -> Void = { _ in }
    /// Told on the main actor. Set it before the camera starts.
    @MainActor var onInterruption: (Interruption) -> Void = { _ in }
    // Touched only on `queue`.
    /// The person turned the flashlight on and it should still be lit. iOS turns it off whenever the
    /// session changes, as when the microphone joins it for a video.
    private var wantsTorch = false
    /// The sound is ready but the microphone, which waits for `joinWaitingMicrophone()`.
    private var microphoneWaits = false
    private var torchObservation: NSKeyValueObservation?
    private var input: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var controls = Controls()
    private var isConfigured = false
    /// The `start()` that no frame has come for yet.
    private var awaitedStart: Int?
    /// By their settings' id. A photo thrown away before it was ready can still be on its way when
    /// the next one is taken.
    private var photoRequests: [Int64: PhotoRequest] = [:]
    /// What waits for the photos on their way (`afterPhotos(_:)`).
    private var waitingForPhotos: [() -> Void] = []
    private var recording = Recording.idle
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var observers: [any NSObjectProtocol] = []
    private var topRegion: CGRect?
    private var lastTopMeasurement = CMTime.negativeInfinity

    /// `takesPhotos` keeps the latest frame and measures the brightness behind the status bar.
    init(takesPhotos: Bool = false) {
        frameOutput = takesPhotos ? AVCaptureVideoDataOutput() : nil
        super.init()
        // A call that starts or rings takes the microphone, so a video stops here and is kept as
        // far as it got.
        observers.append(NotificationCenter.default.addObserver(
            forName: PaeoniaAudioSession.callWillTakeAudio, object: nil, queue: nil
        ) { [weak self] _ in
            self?.stopRecording()
        })
        observeInterruptions()
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Asks for camera access when needed and sets the session up with the back camera, or the
    /// front one for a video message to the partner.
    func prepare(position: AVCaptureDevice.Position = .back) async -> Availability {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return .denied }
        default:
            return .denied
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configure(position: position) ? .ready : .unavailable)
            }
        }
    }

    /// Asking for the camera is not enough to know that it shows something, so `onFrames` answers with
    /// `start` when a frame has come. Without one within a second the camera starts over, once.
    func start(_ start: Int = 0) {
        queue.async {
            self.afterPhotos {
                guard self.isConfigured else { return }
                // A camera without frames, such as a call's video message, has nothing to wait for.
                let hasFrames = self.frameOutput?.connection(with: .video) != nil
                self.awaitedStart = hasFrames ? start : nil
                if !self.session.isRunning { self.session.startRunning() }
                guard hasFrames else {
                    Task { @MainActor in self.onFrames(start) }
                    return
                }
                self.queue.asyncAfter(deadline: .now() + 1) {
                    self.afterPhotos {
                        guard self.awaitedStart == start, !self.session.isInterrupted,
                              case .idle = self.recording
                        else { return }
                        self.session.stopRunning()
                        self.session.startRunning()
                    }
                }
            }
        }
    }

    private func observeInterruptions() {
        let events: [(Notification.Name, Interruption)] = [
            (AVCaptureSession.wasInterruptedNotification, .taken),
            (AVCaptureSession.interruptionEndedNotification, .givenBack),
            (AVCaptureSession.runtimeErrorNotification, .broken),
        ]
        for (name, event) in events {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: session, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in self?.onInterruption(event) }
            })
        }
    }

    /// Also turns the flashlight off. A photo on its way is finished first.
    func stop() {
        queue.async {
            self.afterPhotos {
                self.wantsTorch = false
                self.awaitedStart = nil
                guard self.isConfigured else { return }
                _ = self.applyTorch(false)
                // Also when iOS has the camera, or iOS starts it again by itself afterwards.
                self.session.stopRunning()
                self.latestFrame.withLock { $0 = nil }
            }
        }
    }

    /// Switches between the back and front camera. Not while a video records. Returns what the
    /// camera in use now can change, its zoom back at the main lens.
    func flip() async -> Controls {
        await withCheckedContinuation { continuation in
            queue.async {
                self.afterPhotos {
                    if case .idle = self.recording {
                        let next: AVCaptureDevice.Position = self.input?.device.position == .front ? .back : .front
                        _ = self.configure(position: next)
                    }
                    continuation.resume(returning: self.controls)
                }
            }
        }
    }

    /// Keeps `layer` upright as the screen turns. An iPad turns with the device, an iPhone
    /// stays portrait.
    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        nonisolated(unsafe) let layer = layer
        queue.async {
            self.previewLayer = layer
            self.updateRotationCoordinator()
        }
    }

    /// Takes a photo as it looks in the viewfinder. Nil when the capture failed. The camera spends a
    /// few tenths of a second on its multi-frame processing, so `still()` stands in until it is done.
    /// iOS takes the photo from the frames it already has (zero shutter lag), so both show the same
    /// moment.
    func capture() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.isConfigured, self.session.isRunning,
                      let connection = self.photoOutput.connection(with: .video)
                else {
                    continuation.resume(returning: nil)
                    return
                }
                self.matchViewfinder(connection)
                let settings = AVCapturePhotoSettings()
                let id = settings.uniqueID
                self.photoRequests[id] = PhotoRequest(continuation: continuation)
                self.photoOutput.capturePhoto(with: settings, delegate: self)
                // The output answers for every photo. If it ever doesn't, the photo has failed.
                self.queue.asyncAfter(deadline: .now() + Self.longestPhoto) { self.finishPhoto(id) }
            }
        }
    }

    private static let longestPhoto: TimeInterval = 10

    /// Runs on `queue`.
    private func finishPhoto(_ id: Int64) {
        guard let request = photoRequests.removeValue(forKey: id) else { return }
        request.continuation.resume(returning: request.data)
        guard photoRequests.isEmpty else { return }
        let waiting = waitingForPhotos
        waitingForPhotos = []
        for work in waiting { work() }
    }

    /// Runs on `queue`. Changing the session while a photo is being taken can make the camera drop the
    /// photo, so such work waits here, in order.
    private func afterPhotos(_ work: @escaping () -> Void) {
        if photoRequests.isEmpty { work() } else { waitingForPhotos.append(work) }
    }

    /// Records a video into `directory` and returns its file once the recording ends: on
    /// `stopRecording()`, at `Story.maxVideoDurationMs`, or when the system interrupts the
    /// camera, such as for a phone call or the app leaving the screen. An interrupted
    /// recording is kept when the file is usable. Nil when nothing usable was recorded.
    ///
    /// `withSound` adds the microphone. Without it, or during a call, the video is silent.
    func record(into directory: URL, withSound: Bool) async -> URL? {
        // Claimed before the audio setup, so a stop that comes during it is kept.
        guard await claimRecorder() else {
            // The press may have let the microphone in before iOS took the camera.
            if withSound { releaseSound() }
            return nil
        }
        var hasSound = withSound && !PaeoniaAudioSession.isCallActive
        // After `prepareSound()` the sound is ready. Setting it up again with the
        // microphone in the session takes over half a second.
        if hasSound, await !hasMicrophone() {
            do {
                try await DailyVoiceAudioSession.configureForRecording()
            } catch {
                hasSound = false
            }
        }
        defer {
            if hasSound { DailyVoiceAudioSession.deactivate() }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("\(UUID().uuidString.lowercased()).mov")
        let withMicrophone = hasSound
        return await withCheckedContinuation { continuation in
            queue.async {
                self.afterPhotos {
                    self.startRecording(to: fileURL, withSound: withMicrophone, continuation: continuation)
                }
            }
        }
    }

    /// Ends the recording. A recording runs at least `minimumRecording`, so a quick hold
    /// still makes a video that can be played.
    func stopRecording() {
        queue.async {
            switch self.recording {
            case .idle:
                break
            case .claimed:
                self.recording = .claimed(stopRequested: true)
            case let .starting(continuation, _):
                self.recording = .starting(continuation, stopRequested: true)
            case .recording:
                let elapsed = self.movieOutput.recordedDuration.seconds
                let remaining = elapsed.isFinite ? max(0, Self.minimumRecording - elapsed) : Self.minimumRecording
                self.queue.asyncAfter(deadline: .now() + remaining) {
                    if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
                }
            }
        }
    }

    private func claimRecorder() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.isConfigured, self.session.isRunning, case .idle = self.recording else {
                    continuation.resume(returning: false)
                    return
                }
                self.recording = .claimed(stopRequested: false)
                continuation.resume(returning: true)
            }
        }
    }

    private static let minimumRecording: TimeInterval = 1

    /// Runs on `queue`.
    private func startRecording(
        to fileURL: URL,
        withSound: Bool,
        continuation: CheckedContinuation<URL?, Never>
    ) {
        guard case let .claimed(stopRequested) = recording else {
            continuation.resume(returning: nil)
            return
        }
        guard session.isRunning, let connection = movieOutput.connection(with: .video) else {
            recording = .idle
            removeMicrophone()
            continuation.resume(returning: nil)
            return
        }
        recording = .starting(continuation, stopRequested: stopRequested)
        if withSound { addMicrophone() }
        movieOutput.connection(with: .audio)?.isEnabled = withSound && audioInput != nil
        matchViewfinder(connection)
        movieOutput.startRecording(to: fileURL, recordingDelegate: self)
        keepTorch()
    }

    /// Runs on `queue`. Turns and mirrors the output like the viewfinder.
    private func matchViewfinder(_ connection: AVCaptureConnection) {
        if let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelPreview,
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = input?.device.position == .front
        }
    }

    /// Runs on `queue`.
    private func finishRecording(_ fileURL: URL?) {
        let continuation: CheckedContinuation<URL?, Never>
        switch recording {
        case .idle, .claimed:
            if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
            return
        case let .starting(pending, _), let .recording(pending):
            continuation = pending
        }
        recording = .idle
        removeMicrophone()
        continuation.resume(returning: fileURL)
    }

    /// Runs on `queue`. Returns false when there is no camera for `position`. The back camera is
    /// the one that joins the most lenses, so zooming out reaches the ultra wide. It starts at the
    /// main lens.
    private func configure(position: AVCaptureDevice.Position) -> Bool {
        let devices = position == .back
            ? AVCaptureDevice.backCameras()
            : [AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)].compactMap(\.self)
        guard let newInput = devices.lazy.compactMap({ try? AVCaptureDeviceInput(device: $0) }).first else {
            return isConfigured
        }
        // Off before the switch, so it never stays lit behind the front camera.
        wantsTorch = false
        _ = applyTorch(false)
        guard replaceInput(with: newInput) else { return isConfigured }
        observeTorch(of: newInput.device)
        // After the session's commit, which picks the camera's format and with it the zoom range.
        controls = Controls(hasTorch: newInput.device.hasTorch, zoom: newInput.device.zoom(to: 1))
        isConfigured = true
        updateRotationCoordinator()
        return true
    }

    /// Runs on `queue`. Keeps the old camera when the new one can't be added.
    private func replaceInput(with newInput: AVCaptureDeviceInput) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // `.photo` can't record movies. Photos are made smaller before upload anyway.
        session.sessionPreset = .high
        // The app sets the audio session for a recording, so the camera never stops the
        // person's music or takes the session from a call.
        session.automaticallyConfiguresApplicationAudioSession = false
        if let input { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            if let input { session.addInput(input) }
            return false
        }
        session.addInput(newInput)
        input = newInput
        latestFrame.withLock { $0 = nil }
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            movieOutput.maxRecordedDuration = CMTime(value: CMTimeValue(Story.maxVideoDurationMs), timescale: 1_000)
            session.addOutput(movieOutput)
        }
        // Last, so a photo or a video never misses its output for this one.
        if let frameOutput, !session.outputs.contains(frameOutput), session.canAddOutput(frameOutput) {
            frameOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ]
            frameOutput.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(frameOutput)
        }
        return true
    }

    /// Runs on `queue`. The coordinator follows one camera, so a flip needs a new one.
    private func updateRotationCoordinator() {
        guard let device = input?.device, let previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        nonisolated(unsafe) let layer = previewLayer
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.initial, .new]
        ) { _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async {
                layer.connection?.videoRotationAngle = angle
            }
        }
    }
}

// MARK: - Sound

nonisolated extension StoryCamera {
    /// Gets the sound ready while the finger on the shutter may still lift for a photo,
    /// so a hold starts recording about 0.2 s sooner. `releaseSound()` undoes it. With the
    /// flashlight on, the microphone waits for the recording, because adding it blinks the light,
    /// and a photo would be taken in that blink.
    func prepareSound() async {
        guard (try? await DailyVoiceAudioSession.configureForRecording()) != nil else { return }
        await withCheckedContinuation { continuation in
            queue.async {
                self.afterPhotos {
                    if self.isConfigured {
                        self.microphoneWaits = self.wantsTorch
                        if !self.wantsTorch { self.addMicrophone() }
                    }
                    continuation.resume()
                }
            }
        }
    }

    /// With the light on, `prepareSound()` leaves the microphone out, because the light blinks when it
    /// joins and the press may still become a photo. This lets it in once the press is a video, so
    /// the recording starts as soon as the shutter shows it.
    func joinWaitingMicrophone() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.afterPhotos {
                    if self.microphoneWaits { self.addMicrophone() }
                    self.microphoneWaits = false
                    continuation.resume()
                }
            }
        }
    }

    /// After a press that became a photo. Leaves a recording that has started alone. While the
    /// photo is being taken, the microphone stays until it is done.
    func releaseSound() {
        DailyVoiceAudioSession.deactivate()
        queue.async {
            self.afterPhotos {
                self.microphoneWaits = false
                if case .idle = self.recording { self.removeMicrophone() }
            }
        }
    }

    private func hasMicrophone() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.audioInput != nil) }
        }
    }

    /// Runs on `queue`. Adding an input pauses the preview for a moment, which is why it
    /// waits for a finger on the shutter.
    private func addMicrophone() {
        guard audioInput == nil,
              let device = AVCaptureDevice.default(for: .audio),
              let newInput = try? AVCaptureDeviceInput(device: device)
        else { return }
        session.beginConfiguration()
        if session.canAddInput(newInput) {
            session.addInput(newInput)
            audioInput = newInput
        }
        session.commitConfiguration()
        keepTorch()
    }

    /// Runs on `queue`.
    private func removeMicrophone() {
        guard let audioInput else { return }
        session.beginConfiguration()
        session.removeInput(audioInput)
        session.commitConfiguration()
        self.audioInput = nil
        keepTorch()
    }
}

// MARK: - Zoom and focus

nonisolated extension StoryCamera {
    /// What the camera in use can change, with its zoom where it is now.
    func currentControls() async -> Controls {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.controls) }
        }
    }

    /// Zooms the camera in use, also while a video records. `factor` counts the way `CameraZoom` does.
    func setZoom(_ factor: Double) {
        queue.async {
            guard let applied = self.input?.device.setZoom(factor) else { return }
            self.controls.zoom?.factor = applied
        }
    }

    /// Focuses and exposes for `point` in the camera's own coordinates, from 0 to 1 across the
    /// unturned picture (`AVCaptureVideoPreviewLayer.captureDevicePointConverted(fromLayerPoint:)`).
    /// The camera keeps adjusting for that spot as the picture changes.
    func focus(at point: CGPoint) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            // The mode is set after the point, which only takes effect then.
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = point
                device.exposureMode = .continuousAutoExposure
            }
        }
    }
}

// MARK: - Frames

nonisolated extension StoryCamera: AVCaptureVideoDataOutputSampleBufferDelegate {
    /// `region` is on the camera's own unturned frame, from 0 to 1 across it.
    func setTopRegion(_ region: CGRect?) {
        queue.async { self.topRegion = region }
    }

    /// Runs on `queue`, for every frame. Measures the brightness behind the status bar four times a
    /// second.
    func captureOutput(
        _: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard session.isRunning, let frame = sampleBuffer.imageBuffer else { return }
        let latest = Frame(
            pixels: frame,
            angle: Frame.angle(
                ofViewfinder: rotationCoordinator?.videoRotationAngleForHorizonLevelPreview ?? 90,
                ofFrame: connection.videoRotationAngle
            ),
            isMirrored: (input?.device.position == .front) != connection.isVideoMirrored
        )
        latestFrame.withLockUnchecked { $0 = latest }
        if let start = awaitedStart {
            awaitedStart = nil
            Task { @MainActor in onFrames(start) }
        }
        let time = sampleBuffer.presentationTimeStamp
        guard (time - lastTopMeasurement).seconds >= 0.25 else { return }
        lastTopMeasurement = time
        let brightness = topRegion.flatMap { Self.brightness(of: frame, region: $0) }
        Task { @MainActor in onTopBrightness(brightness) }
    }

    private static func brightness(of frame: CVPixelBuffer, region: CGRect) -> Double? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let plane = CVPixelBufferGetBaseAddressOfPlane(frame, 0) else { return nil }
        return PictureBrightness.of(
            plane: plane, width: CVPixelBufferGetWidthOfPlane(frame, 0),
            height: CVPixelBufferGetHeightOfPlane(frame, 0),
            bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(frame, 0), region: region
        )
    }
}

// MARK: - Flashlight

nonisolated extension StoryCamera {
    /// Turns the flashlight on or off while the camera runs. Returns whether it is on, which
    /// stays false when the phone is too hot for it.
    func setTorch(_ isOn: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                self.wantsTorch = self.applyTorch(isOn)
                continuation.resume(returning: self.wantsTorch)
            }
        }
    }

    /// Runs on `queue`, after anything that makes iOS turn the flashlight off. Lights it again when
    /// it should be on, and says so when it can't.
    private func keepTorch() {
        guard wantsTorch, !applyTorch(true) else { return }
        wantsTorch = false
        Task { @MainActor in onTorchChange(false) }
    }

    /// Runs on `queue`. iOS can turn the flashlight off a moment after the change that caused it.
    private func observeTorch(of device: AVCaptureDevice) {
        torchObservation = device.hasTorch ? device.observe(\.torchMode) { [weak self] _, _ in
            guard let self else { return }
            queue.async { self.keepTorch() }
        } : nil
    }

    /// Runs on `queue`. Returns whether the flashlight is on.
    private func applyTorch(_ isOn: Bool) -> Bool {
        guard let device = input?.device, device.hasTorch else { return false }
        let turnsOn = isOn && session.isRunning && !session.isInterrupted && device.isTorchAvailable
        guard (device.torchMode == .on) != turnsOn, (try? device.lockForConfiguration()) != nil else {
            return device.torchMode == .on
        }
        defer { device.unlockForConfiguration() }
        if turnsOn {
            try? device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
        } else {
            device.torchMode = .off
        }
        return device.torchMode == .on
    }
}

extension StoryCamera {
    /// A photo from `capturePhoto` until the output is done with it.
    private struct PhotoRequest {
        let continuation: CheckedContinuation<Data?, Never>
        var data: Data?
    }

    /// A recording from the moment it is asked for until its file is finished.
    private enum Recording {
        case idle
        /// `record` holds the recorder while it sets up the audio session. `stopRequested`
        /// when the finger lifted meanwhile.
        case claimed(stopRequested: Bool)
        /// The output was asked to record and the file has not begun.
        case starting(CheckedContinuation<URL?, Never>, stopRequested: Bool)
        case recording(CheckedContinuation<URL?, Never>)
    }
}

extension StoryCamera: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from _: [AVCaptureConnection]) {
        queue.async {
            guard case let .starting(continuation, stopRequested) = self.recording else { return }
            self.recording = .recording(continuation)
            self.keepTorch()
            if stopRequested { self.stopRecording() }
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from _: [AVCaptureConnection],
        error: Error?
    ) {
        // The 60 second limit, an interruption or a full disk end the recording with an
        // error, and the file is still whole when the output says it finished.
        let finished = error == nil
            || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        if !finished { try? FileManager.default.removeItem(at: outputFileURL) }
        queue.async {
            self.finishRecording(finished ? outputFileURL : nil)
        }
    }
}

extension StoryCamera: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async {
            self.photoRequests[id]?.data = data
        }
    }

    /// The output's last call for a photo. It also comes when the camera dropped the photo
    /// without one.
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
        error _: Error?
    ) {
        let id = settings.uniqueID
        queue.async {
            self.finishPhoto(id)
        }
    }
}
