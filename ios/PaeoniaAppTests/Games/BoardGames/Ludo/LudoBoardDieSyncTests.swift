import RealityKit
import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The 3D board keeps up with the screen's die. If it falls behind, the screen says "Roll again"
/// while the board refuses every throw.
@MainActor
struct LudoBoardDieSyncTests {
    @Test func theDieCanBeThrownAfterThreeChangesInOneFrame() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let steps = DieSteps()
        let board = SteppedBoard(steps: steps).environment(PaeoniaBannerCenter())
        window.rootViewController = UIHostingController(rootView: board)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        try #require(await waitUntil(timeout: .seconds(30)) { @MainActor in steps.isBoardReady })
        let pan = try #require(boardPan(in: window))
        let delegate = try #require(pan.delegate)
        #expect(delegate.gestureRecognizerShouldBegin?(pan) == false)

        // SwiftUI runs an `onChange` action twice in one frame and drops the third change.
        steps.waiting = [.idle(side: .one), .idle(side: .two), .ready]
        steps.start += 1

        let canThrow = await waitUntil { @MainActor in delegate.gestureRecognizerShouldBegin?(pan) == true }
        #expect(steps.die == .ready)
        #expect(canThrow)
    }

    /// The drag that picks up the die, on the board's 3D view.
    private func boardPan(in view: UIView) -> UIPanGestureRecognizer? {
        if view is ARView {
            return view.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first
        }
        return view.subviews.lazy.compactMap { boardPan(in: $0) }.first
    }
}

@Observable
private final class DieSteps {
    var die = LudoDieState.showing(die: 6, side: .one)
    var start = 0
    var isBoardReady = false
    @ObservationIgnored var waiting: [LudoDieState] = []
}

/// Takes the waiting die states one after another within a single frame.
private struct SteppedBoard: View {
    let steps: DieSteps

    var body: some View {
        LudoBoardView(
            board: .initial, lastMove: nil,
            styles: BoardPieceStyles(
                one: BoardPieceStyle(color: .boardGameMine, mark: nil, initial: "A", owner: .one),
                two: BoardPieceStyle(color: .boardGamePartner, mark: nil, initial: "R", owner: .two)
            ),
            me: .one, die: steps.die, movableChoices: [], showsOutcome: false,
            bloomSeed: "die", partnerName: "Robin", onRoll: { _ in }, onChoose: { _ in },
            onReadinessChanged: { steps.isBoardReady = $0 }
        )
        .onChange(of: steps.start) { step() }
        .onChange(of: steps.die) { step() }
    }

    private func step() {
        guard !steps.waiting.isEmpty else { return }
        steps.die = steps.waiting.removeFirst()
    }
}
