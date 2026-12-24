#if DEBUG
import SwiftUI
import Synchronization

/// The letter someone writes while their partner is invited, from the invite screen to Us. The
/// whole journey runs in `Local flow · pairing` with `-paeonia-scenario-partner-joins 1`.
nonisolated extension DeveloperScenario {
    static let waitingLetter: [DeveloperScenario] = [
        waitingLetterInvite, waitingLetterWriting, waitingLetterFull, waitingLetterReading,
        waitingLetterGive, waitingLetterGiveUnfinished, waitingLetterUs, waitingLetterNotSent,
    ]

    static let waitingLetterInvite = DeveloperScenario(
        "waiting-letter-invite", "Letter while waiting · invite",
        "The invite screen with three sentences in the envelope", .pairing
    ) { _ in DeveloperLocalFlowHost(seed: .pairing, waitingLetter: .sentences(3)) }
    static let waitingLetterWriting = DeveloperScenario(
        "waiting-letter-writing", "Letter while waiting · writing",
        "Two sentences in the envelope and one on the paper", .pairing
    ) { _ in DeveloperWaitingLetterView(seed: .sentences(2, unfinished: "the time we got lost")) { .writing($0) } }
    static let waitingLetterFull = DeveloperScenario(
        "waiting-letter-full", "Letter while waiting · full",
        "All ten sentences are in the envelope", .pairing
    ) { _ in DeveloperWaitingLetterView(seed: .sentences(10)) { .writing($0) } }
    static let waitingLetterReading = DeveloperScenario(
        "waiting-letter-reading", "Letter while waiting · reading",
        "Three sentences to change or delete, and one that isn't in the letter yet", .pairing
    ) { _ in DeveloperWaitingLetterView(seed: .sentences(3, unfinished: "the smell of your")) { .reading($0) } }
    static let waitingLetterGive = DeveloperScenario(
        "waiting-letter-give", "Letter while waiting · give",
        "Who joined, and the button that gives the letter", .pairing
    ) { _ in DeveloperWaitingLetterView(seed: .sentences(3, joined: true)) { .giving($0) } }
    static let waitingLetterGiveUnfinished = DeveloperScenario(
        "waiting-letter-give-unfinished", "Letter while waiting · nothing finished",
        "The partner joined before the first sentence was finished", .pairing
    ) { _ in DeveloperWaitingLetterView(seed: .sentences(0, unfinished: "the smell of", joined: true)) { .giving($0) } }
    static let waitingLetterUs = DeveloperScenario(
        "waiting-letter-us", "Letter while waiting · Us",
        "The card on Us after Later", .pairing
    ) { _ in DeveloperLocalFlowHost(seed: .paired, waitingLetter: .sentences(3, joined: true)) }
    static let waitingLetterNotSent = DeveloperScenario(
        "waiting-letter-not-sent", "Letter while waiting · not sent",
        "The letter was given and the server can't be reached", .pairing
    ) { _ in DeveloperLocalFlowHost(seed: .paired, waitingLetter: .notSent) }
}

/// What the envelope holds when a scenario opens.
struct DeveloperWaitingLetterSeed {
    var letter: WaitingLetter?
    var canSend = true

    static let empty = DeveloperWaitingLetterSeed()

    static var notSent: DeveloperWaitingLetterSeed {
        var seed = sentences(3)
        let operations = DeveloperScenarioOperationProvider()
        if let body = seed.letter?.body {
            seed.letter?.stage = .given(
                LetterSend(
                    id: UUID(), content: LetterContent(templateKey: .blank, body: body),
                    operations: LetterSendOperations(
                        reserve: operations.makeOperation(), finalize: operations.makeOperation(),
                        send: operations.makeOperation()
                    )
                ),
                couple: DeveloperScenarioFixture.coupleID
            )
        }
        seed.canSend = false
        return seed
    }

    static func sentences(_ count: Int, unfinished: String = "", joined: Bool = false) -> DeveloperWaitingLetterSeed {
        var letter = WaitingLetter(startedAt: DeveloperScenarioFixture.now)
        letter.sentences = zip(WaitingLetterStart.allCases, endings).prefix(count).map { start, ending in
            WaitingLetter.Sentence(
                id: UUID(), start: start, text: String(localized: start.phrase) + " " + ending
            )
        }
        letter.unfinished = .init(start: letter.nextStart, text: unfinished)
        if joined { letter.stage = .offered(couple: DeveloperScenarioFixture.coupleID) }
        return DeveloperWaitingLetterSeed(letter: letter)
    }

    private static let endings = [
        "the night we missed the last bus and walked home in the rain.",
        "you saved me the window seat without saying anything.",
        "warm bread and that yellow kitchen.",
        "you hum when you think nobody hears it.",
        "how you say hello to every dog.",
        "we drive somewhere and don't talk at all.",
        "I kept the ticket from our first film.",
        "calling me every evening that week in March.",
        "you told them no and meant it.",
        "the one with the pancakes and the power cut.",
    ]

    @MainActor
    func model(
        pairing: any PairingServicing = DeveloperScenarioPairingService(mode: .ready)
    ) -> WaitingLetterModel {
        let canSend = canSend
        return WaitingLetterModel(
            store: DeveloperWaitingLetterStore(letter),
            makeGateway: {
                guard canSend else { throw URLError(.notConnectedToInternet) }
                return DeveloperMailGateway(letters: [], deliveryOptions: nil)
            },
            makePairingService: { pairing },
            operations: DeveloperScenarioOperationProvider(),
            retryDelays: canSend ? [.zero] : [.zero, .zero, .zero],
            now: { DeveloperScenarioFixture.now }
        )
    }
}

/// One letter in memory, so no scenario reads or writes the app's own.
nonisolated final class DeveloperWaitingLetterStore: WaitingLetterStoring {
    private let stored: Mutex<WaitingLetter?>

    init(_ letter: WaitingLetter? = nil) { stored = Mutex(letter) }

    func letter(ownerUserID _: UUID) -> WaitingLetter? { stored.withLock(\.self) }

    func update(ownerUserID _: UUID, _ change: (inout WaitingLetter?) -> Void) -> WaitingLetter? {
        stored.withLock {
            change(&$0)
            return $0
        }
    }

    func purge(ownerUserID _: UUID, scope: LocalPrivacyPurgeScope) {
        stored.withLock {
            if scope == .departingUser || $0?.endsWithCouple == true { $0 = nil }
        }
    }
}

/// One of the letter's screens on its own.
private struct DeveloperWaitingLetterView: View {
    enum Screen {
        case writing(WaitingLetterModel)
        case reading(WaitingLetterModel)
        case giving(WaitingLetterModel)
    }

    @State private var screen: Screen
    @State private var bannerCenter = PaeoniaBannerCenter()

    init(seed: DeveloperWaitingLetterSeed, screen: (WaitingLetterModel) -> Screen) {
        let model = seed.model()
        let joined = seed.letter?.endsWithCouple == true
        model.follow(.init(
            owner: DeveloperScenarioFixture.currentUserID,
            couple: joined ? DeveloperScenarioFixture.coupleID : nil
        ))
        if !joined { model.invitationRunsOut(at: DeveloperScenarioFixture.now.addingTimeInterval(30 * 86_400)) }
        _screen = State(initialValue: screen(model))
    }

    var body: some View {
        Group {
            switch screen {
            case let .writing(model):
                WaitingLetterWritingView(letter: model) {}
            case let .reading(model):
                WaitingLetterReadingView(letter: model)
            case let .giving(model):
                WaitingLetterGivingView(
                    letter: model,
                    partner: .init(
                        name: DeveloperLocalFlowStore.partnerName ?? "Robin",
                        photoAssetID: DeveloperScenarioFixture.partnerUserID
                    ),
                    onLeft: {}, onClose: {}
                )
            }
        }
        .environment(bannerCenter)
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .paeoniaBanner(bannerCenter)
    }
}
#endif
