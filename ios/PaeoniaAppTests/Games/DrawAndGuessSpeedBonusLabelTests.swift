import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The label on the guesser's screen, drawn for real. It used to stay for good when it first
/// showed before the clock started.
@MainActor
struct DrawAndGuessSpeedBonusLabelTests {
    @Test(arguments: [true, false])
    func theLabelGoesWhenTheTimeIsOver(opensBeforeTheFirstLook: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let state = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true)
        )
        var dependencies = GamesTestEnvironment(state: state).dependencies()
        dependencies.now = { .now }
        let viewModel = DrawAndGuessViewModel(dependencies: dependencies, participants: GameFixture.participants)
        // Two seconds are left of the 30.
        let counting = DrawAndGuessSpeedBonus.counting(startedAt: .now.addingTimeInterval(-28))
        viewModel.speedBonus = opensBeforeTheFirstLook ? .open : counting
        window.rootViewController = UIHostingController(
            rootView: DrawAndGuessSpeedBonusLabel(viewModel: viewModel).background(.black)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(300))
        viewModel.speedBonus = counting
        try await Task.sleep(for: .milliseconds(300))
        #expect(showsGold(window))
        let isGone = await waitUntil(timeout: .seconds(8)) { @MainActor in !showsGold(window) }
        #expect(isGone)
    }

    private func showsGold(_ window: UIWindow) -> Bool {
        let size = window.bounds.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let cgImage = image.cgImage, let data = cgImage.dataProvider?.data as Data? else { return false }
        let row = cgImage.bytesPerRow
        return (0..<cgImage.height).contains { y in
            (0..<cgImage.width).contains { x in
                let start = y * row + x * 4
                let pixel = data[start..<(start + 3)]
                return (pixel.max() ?? 0) > 150 && (pixel.max() ?? 0) - (pixel.min() ?? 0) > 80
            }
        }
    }
}
