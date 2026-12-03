import AVFoundation
import QuartzCore
@preconcurrency import LiveKitWebRTC

/// The shape the square front camera sends its frames in. Its formats crop the square sensor to several
/// shapes while it runs (`AVCaptureDeviceFormat.supportedDynamicAspectRatios`), so the frames can take the
/// shape of the partner's tile, which then shows them filled with the least cut. A crop is in the sensor's
/// axes, and an upright phone's frames turn a quarter on their way (`CallHold.cameraRotation`), so 16:9 sends
/// a tall picture upright and a wide one on its side (device probe, 2026-12-03).
nonisolated enum CallFrameShape {
    /// The ratio among `ratios` whose frames, upright to the partner, come nearest `aspectRatio` (width over
    /// height): the one a centered crop to `aspectRatio` keeps the most of. `sideways` is whether the phone is
    /// held on its side, where the frames don't turn a quarter.
    static func ratio(
        nearest aspectRatio: CGFloat, sideways: Bool, in ratios: [AVCaptureDevice.AspectRatio]
    ) -> AVCaptureDevice.AspectRatio? {
        func miss(_ ratio: AVCaptureDevice.AspectRatio) -> CGFloat {
            guard let sensor = sensorAspectRatio(ratio) else { return .infinity }
            return abs(log(sideways ? sensor : 1 / sensor) - log(aspectRatio))
        }
        guard aspectRatio > 0, aspectRatio.isFinite else { return nil }
        return ratios.min { miss($0) < miss($1) }
    }

    /// Width over height in the sensor's axes, read from the name, such as `AVCaptureAspectRatio16x9`.
    static func sensorAspectRatio(_ ratio: AVCaptureDevice.AspectRatio) -> CGFloat? {
        let sides = ratio.rawValue.replacing("AVCaptureAspectRatio", with: "").split(separator: "x")
        guard sides.count == 2, let width = Double(sides[0]), let height = Double(sides[1]), height > 0 else {
            return nil
        }
        return width / height
    }

    /// Puts the camera's crop back to its whole sensor ahead of a start, on LiveKit's capture session queue. A
    /// start sets the capturer's output to the format's whole size, and AVFoundation throws when that doesn't
    /// match the crop, which ended the app at the first flip to both cameras (2026-12-03).
    static func uncrop(_ device: AVCaptureDevice) {
        nonisolated(unsafe) let device = device
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            guard let whole = device.activeFormat.supportedDynamicAspectRatios.first else { return }
            _ = crop(device, to: whole)
        }
    }

    /// Crops `device` to `ratio`, unless it has it, and waits for the crop to take, at most a second, so
    /// the capture session queue's next step sees it. Returns how long it took and its error, or nil
    /// when it was already there or the device couldn't be locked.
    static func crop(_ device: AVCaptureDevice, to ratio: AVCaptureDevice.AspectRatio) -> (CFTimeInterval, Error?)? {
        guard ratio != device.dynamicAspectRatio, (try? device.lockForConfiguration()) != nil else { return nil }
        let began = CACurrentMediaTime()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        device.setDynamicAspectRatio(ratio) { _, error in
            failure = error
            done.signal()
        }
        device.unlockForConfiguration()
        _ = done.wait(timeout: .now() + 1)
        return (CACurrentMediaTime() - began, failure)
    }

    /// The ratio's name as `CallStats` logs it, such as `16x9`.
    static func name(_ ratio: AVCaptureDevice.AspectRatio?) -> String {
        ratio?.rawValue.replacing("AVCaptureAspectRatio", with: "") ?? "none"
    }
}
