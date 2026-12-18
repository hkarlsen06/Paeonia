import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PairingJoinViewModelTests {
    private let userID = "11111111-1111-1111-1111-111111111111"
    private let partnerCode = "02BCDE"

    // MARK: - Checking a code

    @Test func replacingACodeCannotReusePermissionToShareTheFirstDrawing() async throws {
        let service = JoinFlowPairingService(preview: makePreview())
        let model = makeViewModel(service: service)
        #expect(await model.checkCode(partnerCode, currentUserID: userID))
        let consent = try #require(model.drawingConsent(for: partnerCode, restore: false))
        #expect(model.drawingConsent(for: partnerCode, reference: UUID(), restore: false) != consent)
        #expect(await model.checkCode("ABCDEF", currentUserID: userID))
        #expect(model.drawingConsent(for: partnerCode, restore: false) == nil)
        #expect(model.drawingConsent(for: "ABCDEF", restore: false) != consent)
        #expect(await service.acceptedJoins.isEmpty)
    }

    @Test func checkThenAcceptJoinsTheCheckedCodeWithoutAStartDate() async throws {
        let preview = makePreview()
        let service = JoinFlowPairingService(preview: preview)
        let viewModel = makeViewModel(service: service)

        #expect(await viewModel.checkCode(" 02-bcde ", currentUserID: userID))
        #expect(viewModel.preview(for: partnerCode) == preview)
        #expect(viewModel.checkedCode == partnerCode)
        #expect(viewModel.lastError == nil)

        #expect(await accept(viewModel))

        let accepted = await service.acceptedJoins
        #expect(accepted.count == 1)
        #expect(accepted.first?.code == partnerCode)
        #expect(accepted.first?.startedOn == nil)
        // The screen keeps showing who was joined while the app moves on.
        #expect(viewModel.preview(for: partnerCode) == preview)
    }

    @Test func theUsersOwnCodeIsRejected() async throws {
        let ownPreview = makePreview(inviterUserID: userID)
        let viewModel = makeViewModel(service: JoinFlowPairingService(preview: ownPreview))

        #expect(!(await viewModel.checkCode(partnerCode, currentUserID: userID)))

        #expect(viewModel.lastError == .refused(.ownCode))
        #expect(viewModel.preview(for: partnerCode) == nil)
    }

    @Test func aSecondCheckWhileOneIsPendingIsIgnored() async throws {
        let gate = JoinFlowGate()
        let service = JoinFlowPairingService(preview: makePreview(), previewGate: gate)
        let viewModel = makeViewModel(service: service)

        let first = Task { await viewModel.checkCode(partnerCode, currentUserID: userID) }
        await gate.waitUntilWaiting()
        #expect(viewModel.isBusy)

        let second = await viewModel.checkCode("03CDEF", currentUserID: userID)
        let accepted = await accept(viewModel)
        await gate.open()

        #expect(!second)
        #expect(!accepted)
        #expect(await first.value)
        #expect(await service.previewedCodes == [partnerCode])
        #expect(await service.acceptedJoins.isEmpty)
    }

    @Test func aLatePreviewCannotReplaceTheInviteThatOpenedWhileItWasLoading() async throws {
        let gate = JoinFlowGate()
        let service = JoinFlowPairingService(preview: makePreview(), previewGate: gate)
        let model = makeViewModel(service: service)
        let old = Task { await model.checkCode(partnerCode, currentUserID: userID) }
        await gate.waitUntilWaiting()
        #expect(await model.checkCode("03CDEF", currentUserID: userID, replacingCheck: true))
        await gate.open()
        #expect(!(await old.value))
        #expect(model.checkedCode == "03CDEF")
        #expect(model.preview(for: partnerCode) == nil)
        #expect(await service.acceptedJoins.isEmpty)
    }

    // MARK: - Joining

    @Test func acceptJoinsOnlyTheCodeThatWasChecked() async throws {
        let service = JoinFlowPairingService(preview: makePreview())
        let viewModel = makeViewModel(service: service)
        _ = await viewModel.checkCode(partnerCode, currentUserID: userID)

        // A newer link brought another code that has not been checked yet.
        #expect(!(await accept(viewModel, code: "03CDEF")))

        #expect(await service.acceptedJoins.isEmpty)
    }

    /// The first accept reached the server and paired the couple, but its answer
    /// was lost. Retrying used to preview again (the used invite now looks gone)
    /// and send a new operation (the couple now exists), so it always failed.
    @Test func retryAfterLostAcceptAnswerReplaysTheSameOperation() async throws {
        let pairing = LostAnswerPairing()
        let viewModel = PairingJoinViewModel(pairingService: pairing, operationProvider: CountingOperationProvider())

        #expect(await viewModel.checkCode(partnerCode, currentUserID: userID))
        #expect(!(await accept(viewModel)))
        #expect(viewModel.lastError == .joinFailed(.offline))

        // Going back and entering the same code again still replays the join.
        viewModel.clearCheckedCode()
        #expect(await viewModel.checkCode(partnerCode, currentUserID: userID))
        #expect(await accept(viewModel))

        #expect(await pairing.previewCount == 1)
        let operations = await pairing.acceptOperations
        #expect(operations.count == 2)
        #expect(operations.first == operations.last)
    }

    /// The server hashes the restore choice with the operation, so a lost "bring it
    /// back" cannot be replayed as "start fresh".
    @Test func aLostAnswerIsReplayedOnlyForTheSameRestoreChoice() async throws {
        let pairing = LostAnswerPairing()
        let viewModel = PairingJoinViewModel(pairingService: pairing, operationProvider: CountingOperationProvider())
        _ = await viewModel.checkCode(partnerCode, currentUserID: userID)
        _ = await accept(viewModel, restore: true)
        _ = await accept(viewModel, restore: false)

        let operations = await pairing.acceptOperations
        #expect(operations.count == 2)
        #expect(operations.first != operations.last)
    }

    @Test func serverRejectionStartsTheNextAcceptFresh() async throws {
        let pairing = LostAnswerPairing(firstFailure: .server(code: "53300", message: "too many invite attempts"))
        let viewModel = PairingJoinViewModel(pairingService: pairing, operationProvider: CountingOperationProvider())

        _ = await viewModel.checkCode(partnerCode, currentUserID: userID)
        _ = await accept(viewModel)
        _ = await accept(viewModel)

        let operations = await pairing.acceptOperations
        #expect(operations.count == 2)
        #expect(operations.first != operations.last)
    }

    @Test func anUnconfirmedJoinIsNotReplayedForAnotherUser() async throws {
        let pairing = LostAnswerPairing()
        let viewModel = PairingJoinViewModel(pairingService: pairing, operationProvider: CountingOperationProvider())
        _ = await viewModel.checkCode(partnerCode, currentUserID: userID)
        _ = await accept(viewModel)

        viewModel.clearCheckedCode()
        _ = await viewModel.checkCode(partnerCode, currentUserID: "33333333-3333-3333-3333-333333333333")

        #expect(await pairing.previewCount == 2)
    }

    @Test func privateLinkNeedsApprovalOfTheSameAccountAndPreview() async throws {
        let checked = makePreview()
        let service = JoinFlowPairingService(preview: checked)
        let invite = try #require(PendingJoinInvite(code: partnerCode, reference: UUID()))
        let model = PairingJoinViewModel(
            pairingService: service, operationProvider: CountingOperationProvider(), retire: { _, _ in }
        ) {
            reference, code, user, preview in
            #expect(invite.reference == reference && code == invite.code)
            #expect(user == self.userID && preview == checked)
            return checked.inviteID
        }
        #expect(await model.checkCode(invite.code, currentUserID: userID))
        #expect(!(await model.acceptCheckedInvite(invite, ownerID: UUID().uuidString, preview: checked)))
        #expect(!(await model.acceptCheckedInvite(invite, ownerID: userID, preview: makePreview())))
        #expect(await service.acceptedJoins.isEmpty)
        #expect(await model.acceptCheckedInvite(invite, ownerID: userID, preview: checked))
        #expect(await service.acceptedJoins.first?.privateInviteID == checked.inviteID)
    }

    @Test func aDifferentPrivateInvitationCannotAuthenticateThisJoinAndRestoreUsesNoProof() async throws {
        let checked = makePreview()
        let service = JoinFlowPairingService(preview: checked)
        let invite = try #require(PendingJoinInvite(code: partnerCode, reference: UUID()))
        let model = PairingJoinViewModel(
            pairingService: service, operationProvider: CountingOperationProvider(), retire: { _, _ in }
        ) {
            _, _, _, _ in UUID()
        }
        #expect(await model.checkCode(invite.code, currentUserID: userID))
        #expect(!(await model.acceptCheckedInvite(invite, ownerID: userID, preview: checked)))
        #expect(model.lastError == .privateInvite)
        #expect(await service.acceptedJoins.isEmpty)
        #expect(await model.acceptCheckedInvite(invite, ownerID: userID, preview: checked, restore: true))
        let joins = await service.acceptedJoins
        #expect(joins.count == 1 && joins.first?.privateInviteID == nil)
    }

    @Test func lostPrivateJoinReplyReplaysBothTheOperationAndTheApprovedInvite() async throws {
        let service = LostAnswerPairing()
        let invite = try #require(PendingJoinInvite(code: partnerCode, reference: UUID()))
        var staged = false
        let model = PairingJoinViewModel(
            pairingService: service, operationProvider: CountingOperationProvider(), retire: { _, _ in }
        ) {
            _, _, _, preview in
            guard !staged else { throw PairingInviteCodeError.invalidJoinURL }
            staged = true
            return preview.inviteID
        }
        #expect(await model.checkCode(invite.code, currentUserID: userID))
        let preview = try #require(model.invitePreview)
        #expect(!(await model.acceptCheckedInvite(invite, ownerID: userID, preview: preview)))
        model.clearCheckedCode()
        #expect(await model.checkCode(invite.code, currentUserID: userID))
        #expect(await model.acceptCheckedInvite(invite, ownerID: userID, preview: preview))
        #expect(await service.privateInviteIDs == [preview.inviteID, preview.inviteID])
        let attempts = await service.acceptOperations
        #expect(attempts.count == 2 && attempts.first == attempts.last)
    }

    @Test func startingFreshWithAFormerPartnerAlsoRequiresManualVerification() async throws {
        var checked = makePreview()
        checked.canRestore = true
        let service = JoinFlowPairingService(preview: checked)
        let invite = try #require(PendingJoinInvite(code: partnerCode, reference: UUID()))
        let model = PairingJoinViewModel(
            pairingService: service, operationProvider: CountingOperationProvider(), retire: { _, _ in }
        ) {
            _, _, _, _ in throw PairingInviteCodeError.invalidJoinURL
        }
        #expect(await model.checkCode(invite.code, currentUserID: userID))
        #expect(await model.acceptCheckedInvite(invite, ownerID: userID, preview: checked, restore: false))
        let joins = await service.acceptedJoins
        #expect(joins.count == 1 && joins.first?.privateInviteID == nil)
    }

    // MARK: - Helpers

    private func accept(_ model: PairingJoinViewModel, code: String? = nil, restore: Bool = false) async -> Bool {
        guard let invite = PendingJoinInvite(code: code ?? partnerCode) else { return false }
        return await model.acceptCheckedInvite(
            invite, ownerID: userID, preview: model.invitePreview ?? makePreview(), restore: restore
        )
    }

    private func makePreview(inviterUserID: String = "22222222-2222-2222-2222-222222222222") -> PairingInvitePreview {
        PairingInvitePreview(
            inviteID: UUID(),
            inviterUserID: UUID(uuidString: inviterUserID) ?? UUID(),
            inviterDisplayName: "Robin",
            expiresAt: Date(timeIntervalSince1970: 1_000_000),
            hasSafetyWarning: false,
            inviterPhotoURL: URL(string: "https://actions.paeonia.no/media?token=abc")
        )
    }

    private func makeViewModel(service: JoinFlowPairingService) -> PairingJoinViewModel {
        PairingJoinViewModel(pairingService: service, operationProvider: CountingOperationProvider())
    }
}

// MARK: - Test doubles

extension PairingJoinViewModelTests {
    @Test func halfOfAPrivateCodeCannotOpenOrReuseAJoinPreview() async throws {
        var preview = makePreview()
        preview.typedID = UUID()
        let service = JoinFlowPairingService(preview: preview)
        let model = makeViewModel(service: service)
        #expect(await !model.checkCode(partnerCode, currentUserID: userID))
        #expect(model.lastError == .refused(.missingGroup))
        #expect(model.preview(for: partnerCode) == nil)
        #expect(await model.checkCode(partnerCode, currentUserID: userID, reference: UUID()))
        #expect(await !model.checkCode(partnerCode, currentUserID: userID))
        #expect(model.lastError == .refused(.missingGroup))
        let partial = try #require(PendingJoinInvite(code: partnerCode))
        #expect(await !model.acceptCheckedInvite(partial, ownerID: userID, preview: preview))
        #expect(await service.acceptedJoins.isEmpty)
    }
}

private actor JoinFlowGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var startWatcher: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            waiter = continuation
            startWatcher?.resume()
            startWatcher = nil
        }
    }

    func waitUntilWaiting() async {
        if waiter != nil {
            return
        }

        await withCheckedContinuation { continuation in
            startWatcher = continuation
        }
    }

    func open() {
        waiter?.resume()
        waiter = nil
    }
}

private struct JoinFlowAcceptedJoin: Equatable {
    let code: String
    let startedOn: PairingStartDate?
    let privateInviteID: UUID?
}

// Fakes implement only what joining uses, so unused requirements trap and sync
// bodies need no await.
// swiftlint:disable async_without_await unavailable_function
private actor JoinFlowPairingService: PairingServicing {
    private let preview: PairingInvitePreview?
    private let previewGate: JoinFlowGate?

    private(set) var previewedCodes = [String]()
    private(set) var acceptedJoins = [JoinFlowAcceptedJoin]()

    init(
        preview: PairingInvitePreview? = nil,
        previewGate: JoinFlowGate? = nil
    ) {
        self.preview = preview
        self.previewGate = previewGate
    }

    func previewInvite(codeInput: String) async throws -> PairingInvitePreview? {
        previewedCodes.append(codeInput)
        if previewedCodes.count == 1 { await previewGate?.wait() }
        return preview
    }

    func acceptInvite(
        codeInput: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore _: Bool,
        privateInviteID: UUID?
    ) async throws -> PairingJoinResult {
        acceptedJoins.append(.init(code: codeInput, startedOn: startedOn, privateInviteID: privateInviteID))
        return .paired(coupleID: UUID())
    }

    func createInvite(operation: PairingClientOperation, expiresAt: Date) async throws -> PairingInvite {
        fatalError("unused")
    }

    func validateInvite(_ invite: PairingInvite) async throws -> PairingInviteValidation {
        fatalError("unused")
    }

    func rotateInvite(
        currentInvite: PairingInvite,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite {
        fatalError("unused")
    }

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool {
        fatalError("unused")
    }
}

/// Pairs on the first accept but loses the answer (or rejects it, when
/// `firstFailure` is a server error). Like the server, a replay of the first
/// operation returns the stored result, and any other operation fails.
private actor LostAnswerPairing: PairingServicing {
    private let firstFailure: PaeoniaConvexError?
    private var pairedOperation: PairingClientOperation?
    private(set) var previewCount = 0
    private(set) var acceptOperations = [PairingClientOperation]()
    private(set) var privateInviteIDs = [UUID?]()

    init(firstFailure: PaeoniaConvexError? = nil) {
        self.firstFailure = firstFailure
    }

    func previewInvite(codeInput: String) async throws -> PairingInvitePreview? {
        previewCount += 1
        guard pairedOperation == nil else {
            return nil
        }
        return PairingInvitePreview(
            inviteID: UUID(),
            inviterUserID: UUID(),
            inviterDisplayName: "Robin",
            expiresAt: Date().addingTimeInterval(3_600),
            hasSafetyWarning: false
        )
    }

    func acceptInvite(
        codeInput: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore _: Bool,
        privateInviteID: UUID?
    ) async throws -> PairingJoinResult {
        acceptOperations.append(operation)
        privateInviteIDs.append(privateInviteID)
        if let pairedOperation {
            guard pairedOperation == operation else {
                throw PaeoniaConvexError.server(code: "22023", message: "pairing invite is not pending")
            }
            return .paired(coupleID: UUID())
        }
        if let firstFailure, acceptOperations.count == 1 {
            throw firstFailure
        }
        pairedOperation = operation
        throw URLError(.networkConnectionLost)
    }

    func createInvite(operation: PairingClientOperation, expiresAt: Date) async throws -> PairingInvite {
        fatalError("unused")
    }

    func validateInvite(_ invite: PairingInvite) async throws -> PairingInviteValidation {
        fatalError("unused")
    }

    func rotateInvite(
        currentInvite: PairingInvite,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite {
        fatalError("unused")
    }

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool {
        fatalError("unused")
    }
}

/// Hands out a new operation every time, so a reused one is easy to spot.
@MainActor
private final class CountingOperationProvider: SyncClientOperationProviding {
    private var sequence: Int64 = 0

    func makeOperation() -> PairingClientOperation {
        sequence += 1
        return SyncClientOperation(clientID: UUID(), clientSequence: sequence)
    }
}
// swiftlint:enable async_without_await unavailable_function

extension PairingJoinViewModelTests {
    @Test func theSavedLinkOpensTheInvitersNameAndPhotoForTheJoinScreen() async throws {
        var preview = makePreview()
        preview.inviterDisplayName = nil
        preview.sealedPreview = "pv1.AAAA"
        let code = partnerCode
        let card = PairingInviteCard(name: "Robin", photo: Data([1]))
        let open: PairingJoinViewModel.OpenCard = { _, preview, checked in
            preview.sealedPreview != nil && checked == code ? card : nil
        }
        let linked = PairingJoinViewModel(
            pairingService: JoinFlowPairingService(preview: preview),
            operationProvider: CountingOperationProvider(), openCard: open
        )
        #expect(await linked.checkCode(partnerCode, currentUserID: userID, reference: UUID()))
        let shown = try #require(linked.preview(for: partnerCode))
        #expect(shown.inviterDisplayName == "Robin")
        #expect(shown.inviterPhotoData == Data([1]))
        #expect(linked.drawingConsent(for: partnerCode, restore: false)?.partnerName == "Robin")

        let typed = PairingJoinViewModel(
            pairingService: JoinFlowPairingService(preview: preview),
            operationProvider: CountingOperationProvider(), openCard: open
        )
        #expect(await typed.checkCode(partnerCode, currentUserID: userID))
        #expect(typed.preview(for: partnerCode) == preview)
    }
}
