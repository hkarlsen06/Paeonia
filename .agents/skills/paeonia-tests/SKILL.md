---
name: paeonia-tests
description: When a Paeonia change needs a test and where it goes. Use when deciding whether to add a test, or when writing, fixing or deleting one.
---

# Paeonia tests

Most of the test weight sits on integration and end-to-end tests. Unit tests are a thin layer for pure logic. A test an agent writes for its own change mostly restates the agent's reading of the task, so it costs review time and rarely catches a real bug.

- Do not add tests unless the developer asks for them or a rule in the list below requires one. A behavior change alone does not need a new test.
- These changes need a test in the same change:
  - A new journey that must never break gets a UI test, within the budget below.
  - A bug fix in the pure logic below gets a test.
  - A new rule in the pure logic below gets a case in that logic's existing tests.
- Pure logic that keeps unit tests:
  - parsers and decoders of wire formats
  - date, calendar and time zone math, such as couple-local days, daylight saving and countdowns
  - entitlement, subscription, pricing and access rules
  - authorization checks and the privacy purge on sign-out, leaving and account deletion
  - sync, outbox, retry, merge, conflict and ordering logic
  - game rule engines and streak rules
- Do not write tests that check constants, copy, colors, layout numbers or default values, that repeat the implementation's formula, or that only assert a mock was called.
- Never delete or weaken a failing test to get a green suite. Find out why it fails. If the behavior changed on purpose, update the test and say so in the handoff.
- Delete a test only when the developer asks for a cleanup or the code it covers is removed.

## Where a test goes

Write it at the highest layer that can catch the bug, within the UI test budget. An integration test covers what is stored or sent.

**UI test budget: 10 to 15 long journeys for the whole app.** Each one launches the app once and walks through several screens, because launches and waits are what make UI tests slow. They cover what must never break: signing in, pairing, sending a message, buying, and the like. Extend a journey that already passes through the screen before you add one. A bug on any other screen is fixed and checked in the running app, without a new test.

Run UI tests sparingly: once, when the change is finished, and only the classes that walk through a screen whose behavior you changed. Changes to copy, color or spacing need no UI test run. The full UI suite runs once before each App Store release, on a quiet Mac.

- A UI test in `ios/PaeoniaAppUITests/` drives a real journey through the production root in an interactive local flow (`docs/ios/developer-scenarios.md`). Find controls by accessibility identifier, never by copy, so the test passes in any language, and add an identifier when the control has none. `AccountJourneyUITests` shows the pattern.
- An integration test runs real components with a fake only at the network or OS boundary, such as an iOS test in `ios/PaeoniaAppTests/` that wires a real view model, repository and local store.
- A unit test covers only the pure logic above.

**Keep unit tests lean.** Before writing one, name the real mistake it would catch and check that no existing test catches it. Add a case to an existing test when one fits. Pick the few inputs where the logic can go wrong, such as a boundary, a clock change or a conflict, and work out the expected result by hand instead of copying the code's output. Then break the code on purpose and see the test fail. A test that stays green is worthless, so delete it.

## iOS test gotchas

- With five tabs, the iOS 27 tab bar drops every tab button's accessibility identifier. Find a tab by position: `app.tabBars.firstMatch.buttons.element(boundBy:)`.
- An identifier on a broad feature container can replace the identifier of its only native action. Put control identifiers on the action itself, and a screen identifier on an inert heading. Native `Form` rows can be virtualized, so scroll before requiring an offscreen row.
- XCTest is itself an accessibility client, so an ordinary launch turns on the app's optional controls. Journeys that need them use `launchWithExtraAccessibilityTools()`. The settings journey sets the policy input with the Debug-only `-paeonia-scenario-assistive-technology none` or `active` argument. Do not set SwiftUI's `accessibilityEnabled` to false, which leaves the tree too sparse to navigate. These fixtures do not verify VoiceOver or Voice Control.
- The game simulations in `Games/Simulation/` and `Games/ExquisiteCorpse/Simulation/` need the 2 ms `Task.sleep` in their settle loop. With `Task.yield()` the seeds fail at once.
