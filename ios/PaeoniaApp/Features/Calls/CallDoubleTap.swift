/// How long a tap that shows or hides the controls waits for a second tap, which would make it a double-tap that
/// flips the camera instead.
nonisolated enum CallDoubleTap {
    static let interval: Duration = .milliseconds(300)
}
