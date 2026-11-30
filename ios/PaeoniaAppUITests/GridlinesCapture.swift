import XCTest

/// Captures developer scenarios for `scripts/scenario-gridlines`, which draws the alignment guides.
/// For each scenario in `TEST_RUNNER_PAEONIA_GRIDLINES_SCENARIOS` (comma-separated), it writes the
/// screenshot and the accessibility tree's frames to `TEST_RUNNER_PAEONIA_GRIDLINES_OUT/<id>/`.
/// It runs only when the script sets those variables.
final class GridlinesCapture: XCTestCase {
    @MainActor
    func testCapture() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["PAEONIA_GRIDLINES_OUT"],
            let list = environment["PAEONIA_GRIDLINES_SCENARIOS"]
        else {
            throw XCTSkip("Only scripts/scenario-gridlines captures scenarios.")
        }
        executionTimeAllowance = 3_600
        let scenarios = list.split(separator: ",").map(String.init)
        for scenario in scenarios {
            let folder = URL(fileURLWithPath: out).appendingPathComponent(scenario)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // `settings@Notifications` opens the settings scenario, then taps Notifications.
            let steps = scenario.split(separator: "@").map(String.init)
            let app = XCUIApplication()
            app.launchEnvironment["PAEONIA_SCENARIO"] = steps[0]
            app.launchArguments = [
                "-paeonia-scenario-hide-controls", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            ]
            app.launch()
            var screenshot = settledScreenshot()
            for label in steps.dropFirst() {
                let target = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label))
                    .element(boundBy: 0)
                for _ in 0..<6 where !(target.exists && target.isHittable) {
                    app.swipeUp()
                }
                guard target.exists, target.isHittable else {
                    try Data("no hittable \(label)\n".utf8).write(to: folder.appendingPathComponent("skipped.txt"))
                    break
                }
                target.tap()
                screenshot = settledScreenshot()
            }
            // A query on a screen that never stops animating fails the whole test, but a
            // snapshot only throws, so that scenario is skipped instead.
            let tree: XCUIElementSnapshot
            do {
                tree = try app.snapshot()
            } catch {
                try Data("no snapshot: \(error.localizedDescription)\n".utf8)
                    .write(to: folder.appendingPathComponent("skipped.txt"))
                continue
            }
            let json: [String: Any] = [
                "scenario": scenario,
                "scale": screenshot.image.scale,
                "window": Self.rect(app.windows.firstMatch.frame),
                "tree": Self.node(tree),
            ]
            try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
                .write(to: folder.appendingPathComponent("tree.json"))
            try screenshot.pngRepresentation.write(to: folder.appendingPathComponent("screen.png"))
        }
        XCUIApplication().terminate()
    }

    /// Waits for launch fades and map tiles: two screenshots half a second apart must match,
    /// up to eight seconds.
    @MainActor private func settledScreenshot() -> XCUIScreenshot {
        Thread.sleep(forTimeInterval: 1.5)
        var last = XCUIScreen.main.screenshot()
        for _ in 0..<13 {
            Thread.sleep(forTimeInterval: 0.5)
            let next = XCUIScreen.main.screenshot()
            if next.pngRepresentation == last.pngRepresentation { return next }
            last = next
        }
        return last
    }

    @MainActor private static func node(_ snapshot: XCUIElementSnapshot) -> [String: Any] {
        var node: [String: Any] = [
            "type": snapshot.elementType.rawValue,
            "frame": rect(snapshot.frame),
        ]
        if !snapshot.label.isEmpty { node["label"] = snapshot.label }
        if !snapshot.identifier.isEmpty { node["id"] = snapshot.identifier }
        if !snapshot.children.isEmpty { node["children"] = snapshot.children.map { child in Self.node(child) } }
        return node
    }

    private static func rect(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map(Double.init)
    }
}
