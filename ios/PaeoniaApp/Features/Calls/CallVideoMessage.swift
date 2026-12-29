import AVFoundation
import Observation
import SwiftUI

/// Records a short video for the partner after a call they did not answer: the story composer's
/// camera (`StoryCamera`), front camera first, 30 seconds at most, with sound. The take plays on
/// a loop before it is sent. `CallFollowUpModel` makes one when the person taps Video, after the
/// ended call let go of its audio, and keeps a take that a new call interrupted.
@MainActor
@Observable
final class CallVideoMessage {
    enum Phase: Equatable {
        case opening
        /// No camera. `denied` when the person turned camera access off.
        case unavailable(denied: Bool)
        case ready
        case recording
        /// A take plays, waiting to be sent or recorded again.
        case review
        case sending
    }

    static let maxDuration: TimeInterval = 30

    let camera = StoryCamera()
    let preview: StoryCameraPreview.PreviewView
    let player = StoryLoopingPlayer()
    private(set) var phase = Phase.opening
    private(set) var elapsed: TimeInterval = 0
    /// The last send did not save, and the take is still here.
    private(set) var didFailToSend = false
    @ObservationIgnored private var take: URL?
    /// The screen went. A recording that finishes now becomes the take without playing.
    @ObservationIgnored private var isSuspended = false
    /// The person closed the camera, so a recording that finishes now is deleted.
    @ObservationIgnored private var isClosed = false
    /// Taken when the recording starts, so a privacy purge since then drops the take.
    @ObservationIgnored private var ticket = VideoPreparation.ticket()
    @ObservationIgnored private var clock: Task<Void, Never>?

    init() {
        preview = StoryCameraPreview.PreviewView(camera: camera)
    }

    /// A take plays for review, so closing would throw it away.
    var showsTake: Bool {
        phase == .review || phase == .sending
    }

    /// A take waits, or a recording that a new call stopped is still being written into one.
    var holdsTake: Bool {
        take != nil || phase == .recording
    }

    /// Where takes wait until they send. The privacy purge deletes it.
    nonisolated static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CallVideoMessages", isDirectory: true)
    }

    /// Shows the take that waits, or starts the camera.
    func open() async {
        isSuspended = false
        // The recording a new call stopped plays once it is written.
        guard phase != .recording else { return }
        if let take {
            phase = .review
            player.play(take)
            return
        }
        phase = .opening
        switch await camera.prepare(position: .front) {
        case .ready:
            camera.start()
            phase = .ready
        case .denied:
            phase = .unavailable(denied: true)
        case .unknown, .unavailable:
            phase = .unavailable(denied: false)
        }
    }

    func record() {
        guard phase == .ready else { return }
        phase = .recording
        elapsed = 0
        didFailToSend = false
        ticket = VideoPreparation.ticket()
        PaeoniaHaptics.selection()
        clock = Task { [weak self] in
            let start = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, phase == .recording else { return }
                elapsed = min(Self.maxDuration, Date().timeIntervalSince(start))
                if elapsed >= Self.maxDuration {
                    camera.stopRecording()
                    return
                }
            }
        }
        Task {
            // Returns when the recording ends: at Stop, at the limit, or when a call or the
            // system takes the camera, which keeps what was recorded.
            let file = await camera.record(into: Self.directory, withSound: true)
            clock?.cancel()
            guard let file else {
                phase = .ready
                return
            }
            guard !isClosed else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            take = file
            camera.stop()
            phase = .review
            guard !isSuspended else { return }
            PaeoniaHaptics.selection()
            player.play(file)
        }
    }

    func stopRecording() {
        camera.stopRecording()
    }

    /// A press on a volume button or Camera Control does what the round button on screen does then.
    func toggleRecording() {
        switch phase {
        case .ready: record()
        case .recording: stopRecording()
        case .opening, .unavailable, .review, .sending: break
        }
    }

    func flip() {
        guard phase == .ready else { return }
        Task { _ = await camera.flip() }
    }

    /// Throws the take away and opens the camera again.
    func retake() {
        guard phase == .review else { return }
        discardTake()
        Task { await open() }
    }

    /// Queues the take as a video in "Just us", as a reply to the row of the call `callID`.
    /// Returns whether it was saved.
    func send(replyingTo callID: UUID, from account: CallFollowUp.Account) async -> Bool {
        guard phase == .review, let take else { return false }
        phase = .sending
        player.stop()
        do {
            try await CallFollowUp.sendVideo(recording: take, ticket: ticket, replyingTo: callID, from: account)
        } catch {
            didFailToSend = true
            phase = .review
            if FileManager.default.fileExists(atPath: take.path) {
                if !isSuspended { player.play(take) }
            } else {
                // A video the phone cannot read, or one a privacy purge removed, is gone.
                self.take = nil
                await open()
            }
            return false
        }
        self.take = nil
        return true
    }

    /// The screen went away. The camera stops, and a take stays for the next time, as does a
    /// recording that is still being written.
    func suspend() {
        isSuspended = true
        clock?.cancel()
        camera.stopRecording()
        camera.stop()
        player.stop()
    }

    /// The person closed the camera, which throws a take away.
    func close() {
        isClosed = true
        suspend()
        discardTake()
    }

    private func discardTake() {
        player.stop()
        if let take { try? FileManager.default.removeItem(at: take) }
        take = nil
        didFailToSend = false
    }
}

/// The video message camera, over the whole no-answer screen. Closing it with a take to review asks
/// first, because closing throws the take away.
struct CallVideoMessageRecorder: View {
    let model: CallVideoMessage
    let send: () -> Void
    let close: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isConfirmingClose = false

    private var takesButtonPresses: Bool {
        (model.phase == .ready || model.phase == .recording)
            && scenePhase == .active && !AppLockModel.shared.isCovering
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            VideoPlayOnButton(standstill: model.player.standstill) { model.player.playOn() }
            VStack(spacing: PaeoniaSpacing.space16) {
                HStack {
                    closeButton
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                if model.didFailToSend {
                    Text(.callsVideoMessageNotSaved)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                }
                controls
            }
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.space24)
        }
        // A tap or a swipe here never reaches the call screen under it.
        .contentShape(.rect)
        // On letting go, like the button on screen.
        .cameraButtons(
            isOn: takesButtonPresses, onPressBegan: {},
            onPressEnded: { cancelled in if !cancelled { model.toggleRecording() } }
        )
        .accessibilityAddTraits(.isModal)
    }

    private var closeButton: some View {
        Button {
            if model.showsTake { isConfirmingClose = true } else { close() }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityHidden(true)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(.callsVideoMessageClose))
        .accessibilityIdentifier("calls.videoMessage.close")
        .confirmationDialog(
            Text(.callsVideoMessageDiscardTitle), isPresented: $isConfirmingClose, titleVisibility: .visible
        ) {
            Button(role: .destructive, action: close) {
                Text(.callsVideoMessageDiscard)
            }
            .accessibilityIdentifier("calls.videoMessage.discard")
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch model.phase {
        case .review, .sending:
            StoryPlayerLayerView(player: model.player.player, videoGravity: .resizeAspectFill)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        case let .unavailable(denied):
            let message: LocalizedStringResource = denied
                ? .callsVideoMessageCameraDenied : .callsVideoMessageUnavailable
            VStack(spacing: PaeoniaSpacing.space16) {
                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                if denied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        Text(.commonOpenSettings)
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space32)
        case .opening, .ready, .recording:
            StoryCameraPreview(view: model.preview)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .opening, .unavailable:
            EmptyView()
        case .ready:
            HStack(alignment: .top, spacing: 0) {
                CallControlButton(
                    systemImage: "arrow.triangle.2.circlepath.camera.fill", title: .callsFlipCamera,
                    identifier: "calls.videoMessage.flip", action: model.flip)
                CallControlButton(
                    systemImage: "record.circle.fill", title: .callsVideoMessageRecord, fill: .paeoniaRecording,
                    identifier: "calls.videoMessage.record", action: model.record)
                // Keeps Record in the middle.
                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
            }
        case .recording:
            VStack(spacing: PaeoniaSpacing.space12) {
                HStack(spacing: PaeoniaSpacing.space8) {
                    RecordingDot()
                    Text(verbatim: "\(voiceClock(model.elapsed)) / \(voiceClock(CallVideoMessage.maxDuration))")
                        .font(PaeoniaTypography.body.monospacedDigit())
                        .foregroundStyle(.paeoniaTextPrimary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(voiceClock(model.elapsed))
                CallControlButton(
                    systemImage: "stop.fill", title: .callsVideoMessageStop, fill: .paeoniaRecording,
                    identifier: "calls.videoMessage.stop", action: model.stopRecording)
            }
        case .review, .sending:
            HStack(alignment: .top, spacing: 0) {
                CallControlButton(
                    systemImage: "arrow.counterclockwise", title: .callsVideoMessageRetake,
                    identifier: "calls.videoMessage.retake", action: model.retake)
                CallControlButton(
                    systemImage: "arrow.up", title: .callsVideoMessageSend, fill: .paeoniaSuccess,
                    isBusy: model.phase == .sending, identifier: "calls.videoMessage.send", action: send)
            }
        }
    }
}
