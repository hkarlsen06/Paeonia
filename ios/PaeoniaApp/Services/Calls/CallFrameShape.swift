import AVFoundation
import QuartzCore
@preconcurrency import LiveKitWebRTC
import Synchronization

/// The shape the square front camera sends its frames in. Its formats crop the square sensor to several
/// shapes while it runs (`AVCaptureDeviceFormat.supportedDynamicAspectRatios`), so the frames can take the
/// shape of the partner's tile, which then shows them filled with the least cut. A crop is in the sensor's
/// axes, and an upright phone's frames turn a quarter on their way (`CallHold.cameraRotation`), so 16:9 sends
/// a tall picture upright and a wide one on its side (device probe, 2026-12-03).
nonisolated enum CallFrameShape {
    /// The shape, width over height in the sensor's axes, of the front camera's frames once its last crop lands,
    /// nil for a camera with one shape. A frame of another shape is from before the crop, and turned for the new
    /// hold it showed in a shape the partner's screen then laid out for, twice in 100 ms (`CallCameraFrames`).
    static let asked = Mutex<CGFloat?>(nil)
    /// How long frames of another shape wait for a crop, which lands in about 80 ms, before they send anyway.
    static let cropWait: CFTimeInterval = 0.5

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

    /// Puts the camera's crop back to its whole sensor ahead of a start, on LiveKit's capture session queue, and
    /// says whether it is back. A start sets the capturer's output to the format's whole size, and AVFoundation
    /// throws when that doesn't match the crop, which ended the app at the first flip to both cameras (2026-12-03).
    static func uncrop(_ device: AVCaptureDevice) -> Bool {
        let ratios = device.activeFormat.supportedDynamicAspectRatios
        let dimensions = device.activeFormat.formatDescription.dimensions
        let shape = CGFloat(dimensions.width) / CGFloat(max(1, dimensions.height))
        guard let whole = ratios.first(where: { sensorAspectRatio($0) == shape }) ?? ratios.first else { return true }
        // A lock another client holds for a moment, as at a flip, gets a second try. A crop that timed out doesn't,
        // since a second one would hold the capture session queue another second.
        for attempt in 0..<2 where device.dynamicAspectRatio != whole {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            guard crop(device, to: whole) == nil else { break }
        }
        return device.dynamicAspectRatio == whole
    }

    /// Crops `device` to `ratio`, unless it has it, and waits for the crop to take, at most a second, so
    /// the capture session queue's next step sees it. Returns how long it took and its error, or nil
    /// when it was already there or the device couldn't be locked.
    static func crop(_ device: AVCaptureDevice, to ratio: AVCaptureDevice.AspectRatio) -> (CFTimeInterval, Error?)? {
        // A format chosen since the ratio was may not offer it, and AVFoundation throws for one it doesn't.
        guard ratio != device.dynamicAspectRatio, device.activeFormat.supportedDynamicAspectRatios.contains(ratio),
              (try? device.lockForConfiguration()) != nil
        else { return nil }
        let began = CACurrentMediaTime()
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<(any Error)?>(nil)
        device.setDynamicAspectRatio(ratio) { _, error in
            failure.withLock { $0 = error }
            done.signal()
        }
        device.unlockForConfiguration()
        _ = done.wait(timeout: .now() + 1)
        return (CACurrentMediaTime() - began, failure.withLock { $0 })
    }

    /// The ratio's name as `CallStats` logs it, such as `16x9`.
    static func name(_ ratio: AVCaptureDevice.AspectRatio?) -> String {
        ratio?.rawValue.replacing("AVCaptureAspectRatio", with: "") ?? "none"
    }
}
