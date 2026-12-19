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
        _ loader: any PostPairingDataLoading, giftWait: Duration = .seconds(20)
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

/// A canvas that does not read says nothing about a gift.
@MainActor
struct PostPairingUnreadableCanvasTests {
    private let context = PostPairingContext(currentUserID: UUID(), partnerUserID: UUID(), coupleID: UUID())

    private func makeModel(_ loader: any PostPairingDataLoading, giftWait: Duration) -> PostPairingFlowModel {
        let store = TestPairingCelebrationStore()
        store.savePostPairingProgress(PostPairingProgress(), forCoupleID: context.coupleID)
        return PostPairingFlowModel(
            store: store, loader: loader, widgetConfigurations: NoWidgets(),
            loadTimeout: .milliseconds(50), giftWait: giftWait, pendingDelays: [.milliseconds(50)]
        )
    }

    /// The celebration keeps saying Continue, and the asking stops after `giftWait`.
    @Test func anUnreadableCanvasIsNotNamedAsAGift() async throws {
        let loader = GiftSequenceLoader([.unreadable])
        let model = makeModel(loader, giftWait: .milliseconds(300))

        model.prepare(context)
        #expect(await waitUntil { loader.calls >= 3 })
        #expect(!model.isGiftExpected)
        await model.start()
        #expect(model.isFinished)
        #expect(model.screen == nil)

        try await Task.sleep(for: .milliseconds(200))
        let calls = loader.calls
        try await Task.sleep(for: .milliseconds(200))
        #expect(loader.calls == calls)
    }

    @Test func aCanvasThatReadsAgainShowsTheGift() async {
        let loader = GiftSequenceLoader([.unreadable, .unreadable, .ready(PostPairingGift(drawing: PKDrawing()))])
        let model = makeModel(loader, giftWait: .seconds(5))

        model.prepare(context)
        await model.start()

        #expect(model.screen == .gift)
    }

    /// On a slow connection the first read can outlast `loadTimeout`.
    @Test func aSlowFirstReadIsWaitedFor() async {
        let loader = SlowGiftLoader(first: .ready(PostPairingGift(drawing: PKDrawing())), delay: .milliseconds(400))
        let model = makeModel(loader, giftWait: .seconds(5))

        model.prepare(context)
        await model.start()

        #expect(model.screen == .gift)
        #expect(!model.isWaitingForGift)
    }

    /// A read that hangs on a dropped connection does not hold the person past `giftWait`.
    @Test func theWaitEndsAtGiftWaitWhileAReadHangs() async {
        let loader = SlowGiftLoader(first: .pending, delay: .seconds(10))
        let model = makeModel(loader, giftWait: .milliseconds(300))

        model.prepare(context)
        #expect(await waitUntil { await model.isGiftExpected })
        let started = ContinuousClock.now
        await model.start()

        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(model.isFinished)
        #expect(!model.isWaitingForGift)
        model.reset()
    }
}

/// Answers `first` at once, then waits `delay` before each later answer, which repeats `first`.
/// With a `first` that is ready, the first answer waits instead.
private final class SlowGiftLoader: PostPairingDataLoading, @unchecked Sendable {
    private let first: PostPairingGiftLoad
    private let delay: Duration
    private let count = LockedBox(0)

    init(first: PostPairingGiftLoad, delay: Duration) {
        self.first = first
        self.delay = delay
    }

    func partnerGift(partnerUserID _: UUID, currentUserID _: UUID) async -> PostPairingGiftLoad {
        var index = 0
        count.mutate {
            index = $0
            $0 += 1
        }
        if case .ready = first {
            try? await Task.sleep(for: delay)
        } else if index > 0 {
            try? await Task.sleep(for: delay)
        }
        return first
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
