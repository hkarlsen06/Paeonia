/// Whether this phone's pair of cameras may run now (`CallCameraConditions`). A pair that fails on
/// a camera that started, such as one that sent no first frame in time, may have failed only for
/// now, as when iOS stopped the cameras or the capture session was still busy with an earlier
/// start, so it tries once more on its own (`CallCameraMedia.retryDelay`) and again on the person's
/// next ask for both. A camera with no format for a pair can never run beside the other one.
nonisolated struct CallPairTries: Equatable, Sendable {
    /// The phone can run two cameras at once (`CallCameras.canRunBoth`).
    private(set) var isSupported: Bool
    /// The pair failed, so the main camera runs alone until the next try.
    private(set) var hasFailed = false
    private var hasRetried = false

    init(isSupported: Bool) {
        self.isSupported = isSupported
    }

    /// A camera of the pair failed, with `hasFormat` false when it found no format to run in.
    /// Returns true when the pair should try again on its own.
    mutating func failed(hasFormat: Bool) -> Bool {
        guard hasFormat else {
            isSupported = false
            return false
        }
        hasFailed = true
        defer { hasRetried = true }
        return !hasRetried
    }

    /// The wait before trying on its own is over.
    mutating func retry() {
        hasFailed = false
    }

    /// The person asked for both cameras again, such as with a flip from the front camera.
    mutating func askedForBoth() {
        hasFailed = false
        hasRetried = false
    }

    /// Both cameras of the same try sent (`CallCameras.onPairRan`), so a later failure tries again on
    /// its own too.
    mutating func ran() {
        hasRetried = false
    }
}
