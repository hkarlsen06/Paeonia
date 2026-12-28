import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// The mark this person drew, on the rows that open it. The Games model reads it at launch.
@MainActor
struct OwnBoardMarkTests {
    private let gateway = ScriptedBoardGamesGateway()

    private func marks(mine: RemoteBoardGameMark?) -> RemoteBoardGameMarks {
        RemoteBoardGameMarks(userID: GameFixture.me, mine: mine, partner: nil)
    }

    private func heart(savedAfter seconds: TimeInterval = 0) -> RemoteBoardGameMark {
        RemoteBoardGameMark(
            drawing: DeveloperOwnMarkFixture.heart.dataRepresentation().base64EncodedString(),
            updatedAt: GameFixture.now.addingTimeInterval(seconds)
        )
    }

    /// The Games tab's model on a phone that holds `kept` as its copy of the marks.
    private func viewModel(kept: RemoteBoardGameMarks?) -> GamesViewModel {
        let state = GameFixture.state(settings: GameFixture.settings(), game: nil)
        let env = GamesTestEnvironment(state: state)
        env.gateway.setStateToLoad(state)
        var dependencies = env.dependencies()
        dependencies.boardGamesGateway = gateway
        dependencies.boardGamesCache = FileBoardGamesCache.inMemory(marks: kept, ownerUserID: GameFixture.me)
        let viewModel = GamesViewModel(dependencies: dependencies)
        viewModel.configure(participants: GameFixture.participants)
        return viewModel
    }

    private func hasPicture(_ mark: OwnBoardMark) -> Bool {
        if case .drawn(.some) = mark { true } else { false }
    }

    @Test func theKeptMarkIsThereWithoutAConnectionAndNeverForAnotherAccount() async {
        gateway.fail("loadMarks")
        let viewModel = viewModel(kept: marks(mine: heart()))
        #expect(viewModel.ownMark.mark == .reading)

        await viewModel.reload()
        #expect(hasPicture(viewModel.ownMark.mark(of: GameFixture.me)))
        // The tabs have the new account before the Games model does.
        #expect(viewModel.ownMark.mark(of: GameFixture.partner) == .reading)

        var others = GameFixture.participants
        others.currentUserID = GameFixture.partner
        viewModel.configure(participants: others)
        #expect(viewModel.ownMark.mark == .reading)
        await viewModel.reload()
        #expect(viewModel.ownMark.mark == .unread)
    }

    /// Signing in on a new phone.
    @Test func aPhoneWithoutACopyReadsTheMarkOnce() async {
        gateway.setMarksToLoad(marks(mine: heart()))
        let viewModel = viewModel(kept: nil)
        await viewModel.load()
        #expect(hasPicture(viewModel.ownMark.mark))
        await viewModel.load()
        #expect(gateway.calls.filter { $0 == "loadMarks" }.count == 1)
    }

    @Test func theMarkChangesWhenItIsSavedAndGoesWhenItIsRemoved() async throws {
        let viewModel = viewModel(kept: marks(mine: heart()))
        await viewModel.load()
        let first = viewModel.ownMark.mark
        let following = Task { await viewModel.observeStoreChanges() }
        defer { following.cancel() }

        gateway.setMarksToLoad(marks(mine: heart(savedAfter: 60)))
        let editor = try #require(await viewModel.makeMarkEditor())
        #expect(await editor.save())
        #expect(await waitUntil { viewModel.ownMark.mark != first })
        #expect(hasPicture(viewModel.ownMark.mark))

        gateway.setMarksToLoad(marks(mine: nil))
        let second = try #require(await viewModel.makeMarkEditor())
        #expect(await second.useInitial())
        #expect(await waitUntil { viewModel.ownMark.mark == .missing })
    }
}
