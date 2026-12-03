import Foundation

/// What the call says when this person's camera, or its flashlight, didn't do what they asked (`CallCameraNotice`).
extension CallEngine {
    static let cameraNoticeLinger: Duration = .seconds(5)

    /// Each notice replaces the one before. One that passes shows for `cameraNoticeLinger`.
    func showCameraNotice(_ notice: CallCameraNotice?, in run: CallRun) {
        guard run === self.run, !run.isFinished, let center, center.session != nil else { return }
        run.cameraNotice?.cancel()
        run.cameraNotice = nil
        center.session?.cameraNotice = notice
        guard let notice, notice.passes else { return }
        run.cameraNotice = Task { [weak self, weak run] in
            try? await Task.sleep(for: Self.cameraNoticeLinger)
            guard !Task.isCancelled, let self, let run else { return }
            showCameraNotice(nil, in: run)
        }
    }

    /// Heat or Low Power Mode narrowing both cameras to one, and a flashlight that didn't turn on.
    func watchCameraNotices(of media: CallMediaSession, in run: CallRun) {
        media.onBothCamerasBlocked = { [weak self, weak run] block in
            guard let self, let run else { return }
            bothCamerasNarrowed(by: block, in: run)
        }
        media.onBackCameraTorchFailed = { [weak self, weak run] in
            guard let self, let run else { return }
            showCameraNotice(.flashlightUnavailable, in: run)
        }
    }

    func dismissCameraNotice() {
        guard let run else { return }
        showCameraNotice(nil, in: run)
    }
}
