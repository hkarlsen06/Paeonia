import AVFoundation

/// A camera's zoom, counted the way the Camera app counts it, where 1 is the main lens and 0.5
/// the ultra wide. `stops` are the zooms inside the range where the Camera app has a button, such
/// as 1×, 2× and the telephoto lens, and the slider taps the phone as it passes one.
nonisolated struct CameraZoom: Equatable, Sendable {
    /// Past this the picture is too soft to be worth sending.
    static let maxFactor = 10.0

    let range: ClosedRange<Double>
    let stops: [Double]
    var factor: Double

    func clamped(_ factor: Double) -> Double {
        min(max(factor, range.lowerBound), range.upperBound)
    }

    /// Where a tap on the zoom button goes: the next stop above the zoom, and after the last one the
    /// widest the camera goes, as the Camera app's lens buttons cycle.
    var nextStop: Double {
        let lenses = [range.lowerBound] + stops
        return lenses.first { $0 > factor + 0.05 } ?? range.lowerBound
    }

    /// `factor` as the zoom buttons and the slider write it, such as 0.5× and 2×.
    static func label(_ factor: Double) -> String {
        factor.formatted(.number.precision(.fractionLength(0...1))) + "×"
    }
}

nonisolated extension AVCaptureDevice {
    /// Zooms to `factor`, kept inside the camera's range, and returns the zoom with its range and
    /// stops, or nil when it cannot zoom. Call it on the queue that configures the camera.
    func zoom(to factor: Double) -> CameraZoom? {
        guard let range = zoomRange, let factor = setZoom(factor) else { return nil }
        return CameraZoom(range: range, stops: zoomStops(in: range), factor: factor)
    }

    /// Zooms to `factor` in the Camera app's units, kept inside the camera's range. Returns the zoom
    /// it set, or nil when the camera can't zoom or would not take it.
    func setZoom(_ factor: Double) -> Double? {
        guard let range = zoomRange else { return nil }
        let applied = min(max(factor, range.lowerBound), range.upperBound)
        do {
            try lockForConfiguration()
        } catch {
            return nil
        }
        // Kept inside the device's own range too, because one outside it throws.
        videoZoomFactor = min(
            max(CGFloat(applied) / displayVideoZoomFactorMultiplier, minAvailableVideoZoomFactor),
            maxAvailableVideoZoomFactor
        )
        unlockForConfiguration()
        return applied
    }

    /// In the Camera app's units, up to `CameraZoom.maxFactor`. Nil when the camera cannot zoom.
    private var zoomRange: ClosedRange<Double>? {
        let multiplier = displayVideoZoomFactorMultiplier
        let lower = Double(minAvailableVideoZoomFactor * multiplier)
        let upper = min(Double(maxAvailableVideoZoomFactor * multiplier), CameraZoom.maxFactor)
        return lower < upper ? lower...upper : nil
    }

    /// The main lens at 1×, its 2× crop, which every Camera app since the iPhone 14 Pro offers, and
    /// each lens the camera switches to as it zooms, inside the ends of `range`.
    private func zoomStops(in range: ClosedRange<Double>) -> [Double] {
        let multiplier = Double(displayVideoZoomFactorMultiplier)
        // Rounded, so a lens at 0.999× counts as the 1× stop.
        let lenses = virtualDeviceSwitchOverVideoZoomFactors.map {
            ($0.doubleValue * multiplier * 100).rounded() / 100
        }
        return Set([1, 2] + lenses)
            .filter { range.lowerBound < $0 && $0 < range.upperBound }
            .sorted()
    }

    /// The back cameras, the one that joins the most lenses first, so zooming out reaches the
    /// ultra wide. The plain wide lens comes last.
    static func backCameras() -> [AVCaptureDevice] {
        DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        ).devices
            .sorted { $0.constituentDevices.count > $1.constituentDevices.count }
    }
}
