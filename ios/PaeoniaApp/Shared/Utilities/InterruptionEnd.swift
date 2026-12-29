import AVFoundation

/// Runs `resume` when an alarm or a declined call is over. The system pauses every player for one, and
/// starts none of them again. Headphones that come out are no such pause, so the video stays still then.
final class InterruptionEnd {
    private let observer: any NSObjectProtocol

    init(resume: @escaping @MainActor () -> Void) {
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main
        ) { notification in
            let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            guard context?.recommendation != .shouldNotResume else { return }
            MainActor.assumeIsolated(resume)
        }
    }

    isolated deinit { NotificationCenter.default.removeObserver(observer) }
}
