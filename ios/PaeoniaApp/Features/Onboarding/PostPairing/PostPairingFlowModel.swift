import Observation
import PencilKit
import UIKit

/// Who the first day sequence loads for. The names are only shown, so they reach
/// the views without restarting the loads.
nonisolated struct PostPairingContext: Equatable, Sendable {
    let currentUserID: UUID
    let partnerUserID: UUID
    let coupleID: UUID
}

/// Runs the first day sequence between the pairing celebration and the tabs, for
/// someone who joined with the partner's code: unwrap the drawing the partner made,
/// draw one back, see it land on a Home Screen, and add the widget when it is missing. Someone who already drew
/// before joining has sent their drawing, so the gift offers Continue in place of the
/// drawing back. Continuing or drawing back leads to today's question. A message
/// opens Just us and Reply later leads straight to Us instead. The person who
/// started the couple made their gifts before the paywall (`InviterSetupModel`) and
/// has no sequence.
///
/// `prepare` starts loading the partner's drawing while the celebration still plays.
/// Right after pairing the partner's phone takes a second or two to wrap their drawing
/// for the couple, or longer when it is locked. A gift on its way is asked for again
/// while the celebration names it, and until `giftWait` after the person asks for it.
/// `start` then decides from what loaded and from this phone's progress for the couple
/// (`PostPairingProgress`). A gift that was opened but has no drawing back yet shows
/// again already open until a reply option is chosen. Once a drawing went back
/// the gift never shows again. A gift that fails to load or takes too long ends the
/// sequence at once.
@Observable
final class PostPairingFlowModel {
    enum Screen: Equatable {
        case gift
        /// The drawing that went back, on a picture of a Home Screen: where it landed, then,
        /// for someone without the widget, how to add it. One screen, so the picture stays
        /// while the nudge comes in around it.
        case sentDrawing(SentDrawing)

        /// The view's identity. A change of stage keeps the same view.
        var viewID: String {
            switch self {
            case .gift: "gift"
            case .sentDrawing: "sentDrawing"
            }
        }

        var analyticsName: String {
            switch self {
            case .gift: "post_pairing_gift"
            case let .sentDrawing(sent):
                switch sent.stage {
                case .landed: "post_pairing_drawingLanded"
                case .widgetNudge: "post_pairing_widgetNudge"
                }
            }
        }

        /// Steps known to follow this one, for the progress bar.
        fileprivate var stepsAfter: Int {
            switch self {
            case .gift: 0
            case let .sentDrawing(sent): sent.stepsAfter
            }
        }
    }

    private(set) var screen: Screen?
    /// Steps shown so far, the one on screen included.
    private(set) var shownStepCount = 0
    /// Steps shown so far plus the steps still to come. The landed drawing and the widget
    /// step join late, once a drawing went back.
    var stepCount: Int { shownStepCount + (screen?.stepsAfter ?? 0) }
    /// The partner's drawing, set once it has loaded.
    private(set) var gift: PostPairingGiftModel?
    /// The drawing screen, built on the first Draw back and kept until `reset`. A reopen
    /// continues the same drawing, and the screen can fade out after Back or a send.
    private(set) var drawingViewModel: WidgetDrawingViewModel?
    /// The drawing screen is open over the gift.
    private(set) var isDrawing = false
    /// The partner's drawing is on its way and not here yet. The celebration already names
    /// it, and `start` waits for it.
    private(set) var isGiftExpected = false
    /// `start` is waiting for a gift on its way. The view shows that something loads.
    private(set) var isWaitingForGift = false
    /// The partner's drawing did not load. The view shows the banner and clears it.
    private(set) var giftFailure: PaeoniaFailure?
    /// Today's question opens next unless the person chose another way to reply.
    private(set) var destination: PaeoniaDeepLink = .firstDayAnswer
    private(set) var isFinished = false

    private(set) var context: PostPairingContext?
    @ObservationIgnored private let store: any PairingCelebrationStoring
    @ObservationIgnored private let loader: any PostPairingDataLoading
    @ObservationIgnored private let widgetConfigurations: any WidgetConfigurationProviding
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private let giftWait: Duration
    @ObservationIgnored private let pendingDelays: [Duration]
    @ObservationIgnored private let injectedDrawingViewModel: WidgetDrawingViewModel?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingGiftFailure: PaeoniaFailure?
    @ObservationIgnored private var hasStarted = false
    /// `giftWait` after the person asked for the gift. Nil until they ask.
    @ObservationIgnored private var giftDeadline: ContinuousClock.Instant?
    /// The gift's load for the current context has settled.
    @ObservationIgnored private var isLoaded = false
    /// Read with the gift while the celebration plays, so the landed drawing knows what
    /// Continue leads to before it lands. Nil (not read in time) counts as missing, and the
    /// nudge's own check then celebrates a widget that is there.
    @ObservationIgnored private var isWidgetInstalled: Bool?

    init(
        store: any PairingCelebrationStoring,
        loader: any PostPairingDataLoading = LivePostPairingDataLoader(),
        widgetConfigurations: any WidgetConfigurationProviding = WidgetCenterConfigurations(),
        loadTimeout: Duration = .seconds(2),
        giftWait: Duration = .seconds(20),
        pendingDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(1), .seconds(2), .seconds(3)],
        drawingViewModel: WidgetDrawingViewModel? = nil
    ) {
        self.store = store
        self.loader = loader
        self.widgetConfigurations = widgetConfigurations
        self.loadTimeout = loadTimeout
        self.giftWait = giftWait
        self.pendingDelays = pendingDelays
        injectedDrawingViewModel = drawingViewModel
    }

    // MARK: Loading

    /// Starts over and loads for `context`. The same context again does nothing,
    /// so the last step stays on screen while the root animates it away.
    func prepare(_ context: PostPairingContext) {
        guard context != self.context else {
            return
        }
        reset()
        self.context = context
        loadTask = Task { [weak self] in
            await self?.loadGift(context)
        }
    }

    /// Forgets everything, for when the paired screen goes away (sign-out or
    /// unpair). The same couple can then start over.
    func reset() {
        loadTask?.cancel()
        loadTask = nil
        gift?.stop()
        context = nil
        screen = nil
        shownStepCount = 0
        gift = nil
        drawingViewModel = nil
        isDrawing = false
        giftFailure = nil
        isGiftExpected = false
        isWaitingForGift = false
        isFinished = false
        destination = .firstDayAnswer
        pendingGiftFailure = nil
        hasStarted = false
        giftDeadline = nil
        isLoaded = false
        isWidgetInstalled = nil
    }

    /// The celebration names the gift as soon as it is here. A gift opened before an
    /// app kill comes back open. A canvas that does not read is asked again for `giftWait`,
    /// or for as long as a gift is on its way.
    private func loadGift(_ context: PostPairingContext) async {
        async let installed = WidgetNudgeModel.isWidgetInstalled(configurations: widgetConfigurations)
        let readDeadline = ContinuousClock.now + giftWait
        var giftLoad = await loader.partnerGift(
            partnerUserID: context.partnerUserID,
            currentUserID: context.currentUserID
        )
        var tries = 0
        while isCurrent(context), !hasWaitedForGift {
            if case .pending = giftLoad {
                isGiftExpected = true
            } else if case .unreadable = giftLoad, isGiftExpected || ContinuousClock.now < readDeadline {
                // Ask again.
            } else {
                break
            }
            let delay = pendingDelays.isEmpty ? .seconds(1) : pendingDelays[min(tries, pendingDelays.count - 1)]
            tries += 1
            guard (try? await Task.sleep(for: delay)) != nil, isCurrent(context) else {
                break
            }
            giftLoad = await loader.partnerGift(
                partnerUserID: context.partnerUserID,
                currentUserID: context.currentUserID
            )
        }
        let isInstalled = await installed
        guard isCurrent(context) else {
            return
        }
        isWidgetInstalled = isInstalled
        isGiftExpected = false
        switch giftLoad {
        case .none, .pending, .unreadable:
            break
        case let .ready(loadedGift):
            gift = PostPairingGiftModel(gift: loadedGift, isOpened: progress(for: context).openedGift)
        case let .failed(failure):
            pendingGiftFailure = failure
        }
        isLoaded = true
    }

    private func isCurrent(_ context: PostPairingContext) -> Bool {
        !Task.isCancelled && self.context == context
    }

    /// The person asked for the gift `giftWait` ago and it is still on its way. Until they ask,
    /// the celebration keeps naming it: the partner's phone may be in a pocket and share it
    /// only once they open the app.
    private var hasWaitedForGift: Bool {
        giftDeadline.map { ContinuousClock.now >= $0 } ?? false
    }

    // MARK: Steps

    /// Shows the gift, or ends the sequence when there is none or it went back
    /// already. Waits for the gift's load up to `giftWait`, and shows that it waits
    /// once `loadTimeout` has passed.
    func start() async {
        guard !hasStarted, let context else {
            return
        }
        if giftDeadline == nil { giftDeadline = .now + giftWait }
        await waitForLoad()
        if !isLoaded {
            isWaitingForGift = true
            while !isLoaded, !hasWaitedForGift, !Task.isCancelled, self.context == context {
                try? await Task.sleep(for: .milliseconds(50))
            }
            isWaitingForGift = false
            if !isLoaded, hasWaitedForGift, self.context == context {
                // The wait is over, so a read still under way no longer matters.
                loadTask?.cancel()
                isGiftExpected = false
            }
        }
        guard !Task.isCancelled, self.context == context, !hasStarted else {
            return
        }
        hasStarted = true

        guard !progress(for: context).drewBack else {
            finish()
            return
        }
        guard gift != nil else {
            giftFailure = pendingGiftFailure
            finish()
            return
        }
        show(.gift)
    }

    /// Awaiting the load task itself would outlast the timeout, since waiting on a
    /// task's value ignores cancellation, so this checks a flag instead.
    private func waitForLoad() async {
        let deadline = ContinuousClock.now + loadTimeout
        while !isLoaded, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func finish() {
        isFinished = true
    }

    private func show(_ next: Screen) {
        screen = next
        shownStepCount += 1
    }

    /// Where the sequence is for the onboarding progress bar. The steps shown before
    /// the one on screen count as finished. Nil until the first step shows.
    var onboardingStage: OnboardingStage? {
        guard screen != nil else {
            return nil
        }
        return .firstDay(finished: shownStepCount - 1, total: stepCount)
    }

    private func progress(for context: PostPairingContext) -> PostPairingProgress {
        store.postPairingProgress(forCoupleID: context.coupleID) ?? PostPairingProgress()
    }

    /// Saves how far the person got for this couple.
    private func saveProgress(_ change: (inout PostPairingProgress) -> Void) {
        guard let context else {
            return
        }
        var updated = progress(for: context)
        change(&updated)
        store.savePostPairingProgress(updated, forCoupleID: context.coupleID)
    }

    func clearGiftFailure() {
        giftFailure = nil
    }
}

extension PostPairingFlowModel {
    // MARK: Gift

    /// The envelope was tapped. Saved right away, so the gift never plays twice.
    func giftOpened() {
        saveProgress { $0.openedGift = true }
    }

    /// Someone who drew before joining moves on from the opened gift without drawing back.
    /// Saved as a drawing back, so the gift never shows again, and the widget step is
    /// left out since the widget was offered before the paywall.
    func giftContinued() {
        guard screen == .gift, gift?.drewBeforeJoining == true else {
            return
        }
        saveProgress { $0.drewBack = true }
        finish()
    }

    /// Only an unwrapped gift can be answered later or in Just us. Neither path
    /// should open a required question on the way to the tabs.
    func leaveGift(openChat: Bool) {
        guard !isFinished, screen == .gift, !isDrawing, let gift,
              gift.phase == .finished, !gift.drewBeforeJoining else { return }
        if !openChat {
            saveProgress { $0.deferredGiftRevisionID = gift.revisionID }
        }
        destination = openChat ? .firstDayChat : .us
        finish()
    }

    /// Opens the drawing screen over the gift.
    func drawBack(authorName: String?) {
        guard let context, screen == .gift, !isDrawing else {
            return
        }
        if drawingViewModel == nil {
            drawingViewModel = injectedDrawingViewModel ?? WidgetDrawingViewModel(
                ownerUserID: context.currentUserID,
                coupleID: context.coupleID,
                authorName: authorName
            )
        }
        isDrawing = true
    }

    /// The drawing screen closed without a send. The gift stays under it.
    func drawingClosed() {
        isDrawing = false
    }

    /// The drawing went out, or is waiting for a connection. Saves that a drawing went
    /// back at once, closes the drawing screen, and shows where it landed. With no
    /// picture, the sequence ends. Only works from the gift with the screen open, so a
    /// second call does nothing.
    func drawingSent(_ picture: UIImage?) {
        guard screen == .gift, isDrawing else {
            return
        }
        saveProgress { $0.drewBack = true }
        isDrawing = false
        guard let picture else {
            finish()
            return
        }
        show(.sentDrawing(.landed(picture, nudgeFollows: isWidgetInstalled != true)))
    }

    /// Continue on the landed drawing: the widget step, or the end of the sequence.
    func landedContinued() {
        guard case let .sentDrawing(sent) = screen else {
            return
        }
        switch sent.continuation {
        case nil:
            return
        case .moveOn:
            finish()
        case let .nudge(next):
            show(.sentDrawing(next))
        }
    }

    /// The nudge stays on screen while the sequence fades out.
    func widgetNudgeFinished() {
        finish()
    }
}
