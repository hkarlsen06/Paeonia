import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// Right after pairing the partner's phone still wraps their first drawing for the couple, so
/// the joiner's phone sees it on its way for a second or two.
@MainActor
struct PostPairingGiftWaitTests {
    private let context = PostPairingContext(currentUserID: UUID(), partnerUserID: UUID(), coupleID: UUID())

    private func makeModel(
        _ loader: GiftSequenceLoader, giftWait: Duration = .seconds(20)
    ) -> (PostPairingFlowModel, TestPairingCelebrationStore) {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        let model = PostPairingFlowModel(
            store: store, loader: loader, widgetConfigurations: NoWidgets(),
            loadTimeout: .milliseconds(50), giftWait: giftWait, pendingDelays: [.milliseconds(100)]
        )
        return (model, store)
    }

    /// The celebration names the gift while it is on its way, and the sequence waits for it.
    @Test func aGiftOnItsWayIsWaitedFor() async {
        let loader = GiftSequenceLoader([.pending, .pending, .ready(PostPairingGift(drawing: PKDrawing()))])
        let (model, _) = makeModel(loader)

        model.prepare(context)
        #expect(await waitUntil { await model.isGiftExpected })
        await model.start()

        #expect(model.screen == .gift)
        #expect(model.gift != nil)
        #expect(!model.isGiftExpected)
        #expect(!model.isWaitingForGift)
        #expect(loader.calls == 3)
    }

    /// The partner's phone may be in a pocket and share the gift only once it opens. The
    /// celebration keeps naming it, and `giftWait` counts from when the person asks for it.
    @Test func aGiftIsAwaitedAsLongAsTheCelebrationLasts() async {
        let ready = PostPairingGiftLoad.ready(PostPairingGift(drawing: PKDrawing()))
        let loader = GiftSequenceLoader(Array(repeating: .pending, count: 6) + [ready])
        let (model, _) = makeModel(loader, giftWait: .milliseconds(300))

        model.prepare(context)
        #expect(await waitUntil { loader.calls >= 6 })
        #expect(model.isGiftExpected)
        await model.start()

        #expect(model.screen == .gift)
        #expect(model.gift != nil)
    }

    @Test func aGiftStillOnItsWayAtTheDeadlineEndsTheSequence() async {
        let (model, _) = makeModel(GiftSequenceLoader([.pending]), giftWait: .milliseconds(300))

        model.prepare(context)
        await model.start()

        #expect(model.screen == nil)
        #expect(model.isFinished)
        #expect(!model.isGiftExpected)
    }
}

/// Answers with each load in turn, then keeps answering with the last.
private final class GiftSequenceLoader: PostPairingDataLoading, @unchecked Sendable {
    private let loads: [PostPairingGiftLoad]
    private let count = LockedBox(0)
    var calls: Int { count.value }

    init(_ loads: [PostPairingGiftLoad]) {
        self.loads = loads
    }

    // swiftlint:disable:next async_without_await
    func partnerGift(partnerUserID _: UUID, currentUserID _: UUID) async -> PostPairingGiftLoad {
        var index = 0
        count.mutate {
            index = $0
            $0 += 1
        }
        return loads[min(index, loads.count - 1)]
    }
}

private struct NoWidgets: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [] }
}
