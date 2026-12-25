import Foundation
@testable import PaeoniaApp
import Testing

@MainActor
struct PrivacyPurgeRetryTests {
    /// The step after a finished purge can end another relationship whose purge fails.
    @Test func aPurgeThatFailsWhileTheRetryFinishesIsRetriedToo() async {
        let lifecycle = RootPrivacyLifecycle(
            syncService: TestPaeoniaSyncService(privacyRetryResults: [.completed, .recordsPendingRetry, .completed]),
            retryDelay: .milliseconds(1)
        )
        var completions = 0
        await withCheckedContinuation { done in
            lifecycle.scheduleRecovery {
                completions += 1
                if completions == 1 {
                    await lifecycle.retryPending()
                } else {
                    done.resume()
                }
            }
        }
        #expect(completions == 2)
        #expect(!lifecycle.hasPendingRetry)
    }
}
