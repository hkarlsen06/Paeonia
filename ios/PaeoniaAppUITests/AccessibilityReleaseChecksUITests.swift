import XCTest

/// The release checklist's touch target, invite paste and location text checks, run on the
/// scenarios that show those controls. Each sweep fails on a control under 44 points in
/// the accessibility tree and attaches the tree and a screenshot. It also fails on Apple's
/// hit region audit and attaches every other audit finding, so a finding can be read with
/// its frames, except where AccessibilityJourneyUITests audits the same scenario.
final class AccessibilityReleaseChecksUITests: XCTestCase {
    private static let minimumTarget: CGFloat = 44

    override func setUp() {
        // An audit of a long screen, or five launches, takes more than the default 2 minutes.
        executionTimeAllowance = 300
    }

    @MainActor func testWelcomeTargets() throws { try sweep("welcome", audit: false) }
    @MainActor func testSignInTargets() throws { try sweep("sign-in", audit: false) }
    @MainActor func testCodeEntryTargets() throws { try sweep("pairing-join") }
    @MainActor func testInviteTargets() throws { try sweep("pairing-invite-ready") }
    @MainActor func testPaywallTargets() throws { try sweep("paywall-trial", audit: false) }
    @MainActor func testHomeTargets() throws { try sweep("paired-home", audit: false) }
    @MainActor func testQuestionsTargets() throws { try sweep("questions", audit: false) }
    @MainActor func testAnswerTargets() throws { try sweep("question-answer-flow") }
    @MainActor func testDrawingTargets() throws { try sweep("widget-drawing", scrollingRow: "widgetDrawing.colors") }
    @MainActor func testMemoryEditorTargets() throws { try sweep("memory-editor") }
    @MainActor func testSettingsTargets() throws { try sweep("settings") }
    @MainActor func testGamesHubTargets() throws { try sweep("games-hub-your-turn") }
    @MainActor func testLocationTargets() throws { try sweep("location-live") }

    /// A text field takes taps only on its text, so the box around it focuses it too.
    @MainActor
    func testTappingAFieldsPaddingFocusesIt() throws {
        let app = launch("memory-editor")
        defer { app.terminate() }
        let title = app.textFields.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertFalse(hasFocus(title))
        // 8 points above the text, inside the box's 12-point padding.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -8))
            .tap()
        XCTAssertTrue(waitForFocus(title))
    }

    /// The keyboard leaves the field and Send in view, and Return does what its key says.
    @MainActor
    func testKeyboardLeavesTheFieldAndSendInView() throws {
        let app = launch("question-answer-flow")
        let field = app.descendants(matching: .any)["daily.answer.text"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        XCTAssertTrue(waitForFocus(field))
        let keyboard = app.keyboards.firstMatch
        field.typeText("Rain on the roof")
        let send = app.buttons["daily.flow.primary"]
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.isHittable)
        assertAbove(keyboard, field, send)
        capture(app, "Answer with the keyboard up")
        app.terminate()

        let editor = launch("memory-editor")
        let title = editor.textFields.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        XCTAssertTrue(waitForFocus(title))
        assertAbove(editor.keyboards.firstMatch, title)
        // The title's Return key says Next and moves to the note, without a line break.
        let typed = title.value as? String ?? ""
        title.typeText("\n")
        let note = editor.textFields.element(boundBy: 1)
        XCTAssertTrue(waitForFocus(note))
        XCTAssertEqual(title.value as? String, typed)
        assertAbove(editor.keyboards.firstMatch, note)
        capture(editor, "Memory note after Next")
        editor.terminate()
    }

    @MainActor func testPhotoComposerTargets() throws { try sweep("question-answer-flow", answerFormat: "photo-text") }
    @MainActor func testVoiceComposerTargets() throws { try sweep("question-answer-flow", answerFormat: "voice-text") }

    /// Record asks for the microphone with the system prompt. After a refusal the composer
    /// says how to allow it.
    @MainActor
    func testRecordAsksForTheMicrophoneAndExplainsARefusal() throws {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .microphone)
        app.launchEnvironment["PAEONIA_SCENARIO"] = "question-answer-flow"
        app.launchArguments = [
            "-paeonia-answer-format", "voice-text", "-paeonia-scenario-hide-controls", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        defer { app.terminate() }
        let record = app.buttons["daily.answer.voice.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 15))
        XCTAssertFalse(record.label.isEmpty)
        record.tap()
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "Record did not ask for the microphone")
        attach("Microphone prompt", prompt.debugDescription)
        capture(XCUIApplication(bundleIdentifier: "com.apple.springboard"), "Microphone prompt")
        // The first button is Don't Allow.
        prompt.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["daily.answer.voice.openSettings"].waitForExistence(timeout: 5))
        capture(app, "After refusing the microphone")
    }

    /// A pasted code or link waits for Continue. VoiceOver gets the public code either way.
    @MainActor
    func testInviteCodePasteFillsTheFieldForVoiceOver() throws {
        continueAfterFailure = false
        enum Format: String { case bare, spaced, link }
        let pastes: [(Format, String)] = [
            (.bare, "7K3QXP"),
            (.spaced, "7k3 qxp"),
            (.link, "Join me in Paeonia: https://paeonia.no/join/7k3-qxp")
        ]
        // Welcome shows its paste button while the clipboard holds a link, so leave it empty.
        defer { UIPasteboard.general.items = [] }
        for (format, text) in pastes {
            let app = launch("pairing-join")
            let field = app.descendants(matching: .any)["pairing.codeEntry.field"]
            XCTAssertTrue(field.waitForExistence(timeout: 15))
            XCTAssertFalse(field.label.isEmpty, "The code field has no VoiceOver name")
            UIPasteboard.general.string = text
            let paste = app.buttons["pairing.codeEntry.paste"]
            XCTAssertTrue(paste.waitForExistence(timeout: 5))
            paste.tap()
            let filled = NSPredicate(format: "value == %@", "7K3QXP")
            let expectation = XCTNSPredicateExpectation(predicate: filled, object: field)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, format.rawValue)
            let submit = app.buttons["pairing.codeEntry.submit"]
            XCTAssertTrue(submit.isEnabled)
            XCTAssertTrue(paste.isEnabled)
            submit.tap()
            // Once accepted, neither action can submit a second time.
            XCTAssertFalse(submit.isEnabled)
            XCTAssertFalse(paste.isEnabled)
            attach("Code field after pasting " + format.rawValue, field.label)
            capture(app, "Pasted " + format.rawValue)
            app.terminate()
        }
    }

    @MainActor
    func testRefusedPastedCodeStaysAvailableForCorrection() throws {
        let app = launch("pairing-join-refused")
        defer {
            app.terminate()
            UIPasteboard.general.items = []
        }
        let field = app.descendants(matching: .any)["pairing.codeEntry.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let submit = app.buttons["pairing.codeEntry.submit"]
        XCTAssertFalse(submit.isEnabled)
        UIPasteboard.general.string = "7k3 qxp"
        let paste = app.buttons["pairing.codeEntry.paste"]
        XCTAssertTrue(paste.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        paste.tap()
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(paste.isEnabled)
        XCTAssertEqual(field.value as? String, "7K3QXP")
        XCTAssertFalse(field.label.isEmpty)
    }

    /// The map is never the only place the distance shows. Apart, the Home distance line reads
    /// the distance and how old the partner's place is. Together, Home's bar leaves the distance
    /// out and the heart between the avatars says it. The iPad map card reads the distance, or
    /// that the two are together, and how old the place is. The other states say in text why
    /// there is no distance.
    @MainActor
    func testLocationStateIsReadAsText() throws {
        let spoken = [
            "home-map-apart": "home.map.distance", "paired-home": "home.map.heart",
            "location-live": "location.map", "location-stale": "location.map"
        ]
        let quiet = ["location-not-sharing", "location-current-missing"]
        for scenario in ["home-map-apart", "paired-home", "location-live", "location-stale"] + quiet {
            let app = launch(scenario)
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
            if let identifier = spoken[scenario] {
                let element = app.descendants(matching: .any)[identifier]
                XCTAssertTrue(element.waitForExistence(timeout: 10), "\(scenario) has no \(identifier)")
                XCTAssertFalse(element.label.isEmpty)
                let value = element.value as? String ?? ""
                XCTAssertFalse(value.isEmpty, "\(scenario) reads no location state in \(identifier)")
            }
            let lines = try app.snapshot().flattened()
                .filter { !$0.label.isEmpty || !($0.value as? String ?? "").isEmpty }
                .map { "\($0.elementType.rawValue) \($0.identifier) | \($0.label) | \($0.value as? String ?? "")" }
            attach("\(scenario) spoken text", lines.joined(separator: "\n"))
            capture(app, scenario)
            app.terminate()
        }
    }

    /// With a hardware keyboard connected, as on the shared simulators, iOS shows no
    /// on-screen keyboard and its element has no frame, so there is nothing to cover.
}

extension AccessibilityReleaseChecksUITests {
    @MainActor
    private func assertAbove(_ keyboard: XCUIElement, _ elements: XCUIElement...) {
        guard keyboard.keys.firstMatch.exists else {
            attach("Keyboard", "No on-screen keyboard: a hardware keyboard is connected")
            return
        }
        for element in elements {
            XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY, "\(element) is under the keyboard")
        }
    }

    @MainActor
    private func hasFocus(_ element: XCUIElement) -> Bool {
        element.value(forKey: "hasKeyboardFocus") as? Bool == true
    }

    @MainActor
    private func waitForFocus(_ element: XCUIElement) -> Bool {
        let focused = NSPredicate { _, _ in MainActor.assumeIsolated { self.hasFocus(element) } }
        let expectation = XCTNSPredicateExpectation(predicate: focused, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    /// - Parameter scrollingRow: A row that scrolls sideways. Its controls past the
    ///   screen's edge are checked after a swipe to its end.
    /// - Parameter audit: Off where AccessibilityJourneyUITests already audits the scenario.
    @MainActor
    private func sweep(
        _ scenario: String, answerFormat: String? = nil, scrollingRow: String? = nil, audit: Bool = true
    ) throws {
        continueAfterFailure = true
        let app = launch(scenario, answerFormat: answerFormat)
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        sleep(3)
        attach("\(scenario) accessibility tree", app.debugDescription)
        capture(app, scenario)
        try checkTargets(app, scenario)
        if let scrollingRow {
            let row = app.descendants(matching: .any)[scrollingRow]
            XCTAssertTrue(row.exists, "\(scenario) has no \(scrollingRow)")
            row.swipeLeft()
            sleep(1)
            let last = try row.snapshot().flattened().last { Self.interactiveTypes.contains($0.elementType) }
            XCTAssertTrue(
                last.map { app.windows.firstMatch.frame.contains($0.frame) } ?? false,
                "\(scrollingRow) did not scroll its last control into view"
            )
            capture(app, "\(scenario) after scrolling \(scrollingRow)")
            try checkTargets(app, scenario)
        }
        guard audit else { return }
        // Every finding is attached. Only a hit region fails this test. The contrast audit
        // reports text that measures over 5:1 in the screenshot, so contrast is measured
        // from the pixels instead (docs/release/accessibility.md).
        try app.performAccessibilityAudit { issue in
            self.attach(
                "Audit issue",
                "\(issue.auditType.rawValue) \(issue.compactDescription)\n"
                    + (issue.element?.debugDescription ?? "unavailable")
            )
            return issue.auditType != .hitRegion
        }
    }

    /// Records each control in the window under 44 points.
    @MainActor
    private func checkTargets(_ app: XCUIApplication, _ scenario: String) throws {
        let window = app.windows.firstMatch.frame
        let small = try app.snapshot().flattened(skipping: Self.systemSizedContainers).filter { element in
            Self.interactiveTypes.contains(element.elementType)
                && !Self.exempt(element, scenario: scenario)
                && window.contains(element.frame)
                && (element.frame.width < Self.minimumTarget - 0.5 || element.frame.height < Self.minimumTarget - 0.5)
        }
        for element in small {
            let size = "\(Int(element.frame.width.rounded()))x\(Int(element.frame.height.rounded()))"
            record(XCTIssue(
                type: .assertionFailure,
                compactDescription: "\(scenario): \(size) pt target '\(element.identifier)' '\(element.label)' "
                    + "at \(element.frame.origin)"
            ))
        }
    }

    /// System bars, keyboards and pickers size their own controls, and UIKit gives a bar
    /// button a larger hit area than its frame.
    private static let systemSizedContainers: Set<XCUIElement.ElementType> = [.keyboard, .navigationBar, .datePicker]

    /// Targets under 44 points that are not a defect, with the reason.
    @MainActor
    private static func exempt(_ element: XCUIElementSnapshot, scenario: String) -> Bool {
        switch element.elementType {
        // A slider's frame is its track. UISlider takes touches in a larger area around the thumb.
        case .slider: return true
        // A text field's frame is its lines of text. Its box focuses it on a tap, which
        // testTappingAFieldsPaddingFocusesIt proves.
        case .textField, .textView: return true
        // A Toggle is a UISwitch, which keeps its own 63 by 28 points and ignores the frame it gets.
        case .switch, .toggle: return true
        default: break
        }
        // The system paste button keeps its own 34-point height. controlSize and frame
        // leave it unchanged.
        if ["pairing.codeEntry.paste", "welcome.paste"].contains(element.identifier) { return true }
        // Links inside the agreement sentence (WCAG 2.5.8 inline exception).
        return scenario == "sign-in" && ["terms", "privacy"].contains(element.identifier)
    }

    private static let interactiveTypes: Set<XCUIElement.ElementType> = [
        .button, .link, .textField, .secureTextField, .textView, .switch, .toggle, .slider,
        .stepper, .segmentedControl, .menuButton, .popUpButton, .colorWell, .incrementArrow, .decrementArrow
    ]

    @MainActor
    private func launch(_ scenario: String, answerFormat: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PAEONIA_SCENARIO"] = scenario
        app.launchArguments = [
            "-paeonia-scenario-hide-controls", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if let answerFormat { app.launchArguments += ["-paeonia-answer-format", answerFormat] }
        app.launch()
        return app
    }

    private func attach(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElementSnapshot {
    func flattened(skipping containers: Set<XCUIElement.ElementType> = []) -> [XCUIElementSnapshot] {
        if containers.contains(elementType) { return [] }
        return [self] + children.flatMap { $0.flattened(skipping: containers) }
    }
}
