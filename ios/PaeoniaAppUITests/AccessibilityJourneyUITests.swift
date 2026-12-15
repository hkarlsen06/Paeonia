import XCTest

final class AccessibilityJourneyUITests: XCTestCase {
    @MainActor func testWelcomeAudit() throws { try audit("welcome") }

    @MainActor func testSignInAudit() throws { try audit("sign-in") }

    @MainActor func testPaywallAudit() throws { try audit("paywall-trial") }

    @MainActor func testHomeAudit() throws { try audit("paired-home") }

    @MainActor func testQuestionsAudit() throws { try audit("questions") }

    @MainActor func testMemoryAudit() throws { try audit("memory-detail") }

    @MainActor func testPrivacyAudit() throws { try audit("privacy-safety") }

    @MainActor func testEncryptionSetupAudit() throws { try audit("encryption-setup") }

    @MainActor func testEncryptionHistoryAudit() throws { try audit("encryption-history") }

    @MainActor func testEncryptionCheckAudit() throws { try audit("encryption-changed-key") }

    @MainActor func testEncryptionRecoveryAudit() throws { try audit("encryption-recovery") }

    @MainActor func testEncryptionDeviceLimitAudit() throws {
        try audit("encryption-renew", norwegian: true)
    }

    @MainActor func testEncryptionSettingsAudit() throws { try audit("encryption-settings") }

    @MainActor func testEncryptionDeviceLimitAtAX5InNorwegian() throws {
        try audit("encryption-renew", largestText: true, norwegian: true)
    }

    @MainActor func testEncryptionSettingsAtAX5InNorwegian() throws {
        try audit("encryption-settings", largestText: true, norwegian: true)
    }

    @MainActor func testEncryptionSetupAtAX5InNorwegian() throws {
        try audit("encryption-setup", largestText: true, norwegian: true)
    }

    @MainActor func testEncryptionHistoryAtAX5InNorwegian() throws {
        try audit("encryption-history", largestText: true, norwegian: true)
    }

    @MainActor func testEncryptionCheckAtAX5InNorwegian() throws {
        try audit("encryption-verify", largestText: true, norwegian: true)
    }

    @MainActor func testEncryptionGuideAtAX5InNorwegian() throws {
        try audit("encryption-guide", largestText: true, norwegian: true)
    }

    @MainActor func testHomeAtAX5InNorwegian() throws {
        try audit("paired-home", largestText: true, norwegian: true)
    }

    @MainActor func testSignInAtAX5InNorwegian() throws {
        try audit("sign-in", largestText: true, norwegian: true)
    }

    @MainActor func testDrawingAudit() throws { try audit("widget-drawing") }

    @MainActor func testDrawingAtAX5InNorwegian() throws {
        try audit("widget-drawing", largestText: true, norwegian: true)
    }

    @MainActor func testWelcomeAtAX5InNorwegian() throws {
        try audit("welcome", largestText: true, norwegian: true)
    }

    @MainActor func testPaywallAtAX5InNorwegian() throws {
        try audit("paywall-trial", largestText: true, norwegian: true)
    }

    @MainActor func testAnswerAtAX5InNorwegian() throws {
        try audit("question-answer-flow", largestText: true, norwegian: true)
    }

    @MainActor func testMemoryEditorAtAX5InNorwegian() throws {
        try audit("memory-editor", largestText: true, norwegian: true)
    }

    @MainActor func testSettingsAtAX5InNorwegian() throws {
        try audit("settings", largestText: true, norwegian: true)
    }

    @MainActor
    func testStoriesCanPauseAndNavigateWithoutHoldingOrSwiping() throws {
        continueAfterFailure = false
        let app = launch("avatar-stories-new", extraTools: true)
        let own = app.buttons["stories.own"]
        XCTAssertTrue(own.waitForExistence(timeout: 15))
        own.tap()
        let pause = app.buttons["story.viewer.pause"]
        if pause.waitForExistence(timeout: 2) { pause.tap() }
        let next = app.buttons["story.viewer.next"]
        XCTAssertTrue(next.isHittable)
        XCTAssertFalse(app.buttons["story.viewer.previous"].isEnabled)
        // The old viewer closed after six seconds. A paused story must stay available.
        let disappeared = NSPredicate(format: "exists == false")
        let expiry = XCTNSPredicateExpectation(predicate: disappeared, object: next)
        XCTAssertEqual(XCTWaiter.wait(for: [expiry], timeout: 7), .timedOut)
        capture(app, "Paused story")
        next.tap()
        XCTAssertTrue(own.waitForExistence(timeout: 5))
    }

    @MainActor
    private func audit(_ scenario: String, largestText: Bool = false, norwegian: Bool = false) throws {
        continueAfterFailure = true
        let settings = SimulatorTextSizeSettings(testCase: self)
        try settings.withSize(largestText ? .largestAccessibility : .standard) {
            try auditAtCurrentSystemSize(scenario, largestText: largestText, norwegian: norwegian)
        }
    }

    @MainActor
    private func auditAtCurrentSystemSize(_ scenario: String, largestText: Bool, norwegian: Bool) throws {
        let app = launch(scenario, norwegian: norwegian)
        defer { app.terminate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        let screenshot = app.screenshot()
        capture(screenshot, "\(scenario)-before-audit\(largestText ? "-AX5" : "-standard")\(norwegian ? "-nb" : "-en")")
        var clippedAtBottom = [XCUIElement]()
        // The Dynamic Type audit reflows the hierarchy, invalidating the nodes
        // that describe the pixels in this screenshot. Finish contrast first.
        func review(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
            // A reaction's emoji is a picture in its own colors, sized by `.fixedSize()`. The text
            // checks measure it as letters: its red reads as low contrast and its glyph as clipped.
            if [.contrast, .textClipped].contains(issue.auditType), Self.isOnlyEmoji(issue.element?.label) {
                return true
            }
            if issue.auditType == .contrast, let element = issue.element {
                let frame = element.frame
                // At the bottom of a scroll view the screenshot can contain only the top
                // of a glyph. Measure the same element again once the entire line is visible.
                if frame.minY < screenshot.image.size.height, frame.maxY > screenshot.image.size.height {
                    clippedAtBottom.append(element)
                    return true
                }
                if let ratio = RenderedContrast.ratio(in: frame, of: screenshot), ratio >= RenderedContrast.minimum {
                    return true
                }
            }
            if issue.auditType == .dynamicType, let identifier = issue.element?.identifier,
               Self.fixedSizeByTheSystem.contains(identifier) {
                return true
            }
            self.recordIssue(issue)
            return false
        }
        try app.performAccessibilityAudit(for: .contrast, review)
        if !clippedAtBottom.isEmpty {
            try measureAfterScrolling(clippedAtBottom, in: app, scenario: scenario)
        }
        try app.performAccessibilityAudit(for: .all.subtracting(.contrast), review)
        capture(app, "\(scenario)\(largestText ? "-AX5" : "")\(norwegian ? "-nb" : "-en")")
    }

    @MainActor
    private func recordIssue(_ issue: XCUIAccessibilityAuditIssue) {
        let details = """
        Type: \(issue.auditType.rawValue)
        \(issue.compactDescription)
        \(issue.detailedDescription)
        Element: \(issue.element?.debugDescription ?? "unavailable")
        """
        let attachment = XCTAttachment(string: details)
        attachment.name = "Accessibility issue"
        attachment.lifetime = .keepAlways
        self.add(attachment)
    }

    @MainActor
    private func measureAfterScrolling(_ elements: [XCUIElement], in app: XCUIApplication, scenario: String) throws {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        let scrolled = app.screenshot()
        capture(scrolled, "\(scenario)-scrolled-contrast")
        let tabBar = app.tabBars.firstMatch
        let bottom = tabBar.exists ? tabBar.frame.minY : app.frame.maxY
        for element in elements {
            XCTAssertTrue(element.exists)
            let frame = element.frame
            XCTAssertTrue(app.frame.contains(frame))
            XCTAssertLessThan(frame.maxY, bottom)
            let ratio = try XCTUnwrap(RenderedContrast.ratio(in: frame, of: scrolled))
            XCTAssertGreaterThanOrEqual(ratio, RenderedContrast.minimum, element.label)
        }
        end.press(forDuration: 0.05, thenDragTo: start, withVelocity: .slow, thenHoldForDuration: 0.25)
    }

    /// Text whose size the system holds, which the audit reports as not scaling. The temperature
    /// drop uses `caption2` and grows 3.8 times from Large to AX5. A navigation bar item keeps its
    /// size and shows the large content viewer when held.
    private static let fixedSizeByTheSystem: Set<String> = ["home.partnerStatus.temperature", "questions.streak.count"]

    private static func isOnlyEmoji(_ label: String?) -> Bool {
        guard let label, !label.isEmpty else { return false }
        return label.allSatisfy { character in
            // ❤️ is U+2764, a text symbol, drawn as emoji by the variation selector after it.
            character.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" }
        }
    }

    @MainActor
    private func launch(_ scenario: String, norwegian: Bool = false, extraTools: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        app.launchArguments = ["-paeonia-scenario-hide-controls", "YES"]
        app.launchArguments += norwegian
            ? ["-AppleLanguages", "(nb)", "-AppleLocale", "nb_NO"]
            : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if extraTools {
            app.launchWithExtraAccessibilityTools()
        } else {
            app.launch()
        }
        return app
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        capture(app.screenshot(), name)
    }

    @MainActor
    private func capture(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
