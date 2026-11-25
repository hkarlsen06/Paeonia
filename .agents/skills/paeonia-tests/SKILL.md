---
name: paeonia-tests
description: When a Paeonia change needs a test and where it goes. Use when deciding whether to add a test, or when writing, fixing or deleting one.
---

# Paeonia tests

Most of the test weight sits on integration and end-to-end tests. Unit tests are a thin layer for pure logic. A test an agent writes for its own change mostly restates the agent's reading of the task, so it costs review time and rarely catches a real bug.

- Do not add tests unless the developer asks for them or a rule in the list below requires one. A behavior change alone does not need a new test.
- These changes need a test in the same change:
  - A new or changed public backend function gets a `convex-test` test that someone outside the couple, or without access, is refused.
  - A new cross-screen journey in an interactive local flow gets one UI test.
  - A bug fix in the pure logic below gets a test that fails without the fix.
  - A new rule in the pure logic below gets a case in that logic's existing tests.
- Pure logic that keeps unit tests:
  - parsers and decoders of wire formats
  - date, calendar and time zone math, such as couple-local days, daylight saving and countdowns
  - entitlement, subscription, pricing and access rules
  - authorization checks and the privacy purge on sign-out, leaving and account deletion
  - sync, outbox, retry, merge, conflict and ordering logic
  - game rule engines and streak rules
- Do not write tests that check constants, copy, colors, layout numbers or default values, that repeat the implementation's formula, or that only assert a mock was called.
- Never delete, skip or weaken a failing test to get a green suite. Find out why it fails. If the behavior changed on purpose, update the test and say so in the handoff.
- Delete a test only when the developer asks for a cleanup or the code it covers is removed.

## Where a test goes

Write it at the highest layer that can catch the bug. Prefer a UI test when the bug would show on screen, and an integration test when it would show in what is stored or sent.

- A UI test in `ios/PaeoniaAppUITests/` drives a real journey through the production root. Launch an interactive local flow with `app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-<seed>"` (`docs/developer-scenario-harness.md`). Find controls by accessibility identifier, never by copy, so the test passes in any language, and add an identifier when the control has none. `AccountJourneyUITests` shows the pattern.
- An integration test runs real components with a fake only at the network or OS boundary: a backend `convex-test` test in `backend/convex/*.test.ts`, or an iOS test in `ios/PaeoniaAppTests/` that wires a real view model, repository and local store.
- A unit test covers only the pure logic above.

Backend test mechanics (fake timers, pushes, workpools, presence) are in the `paeonia-backend` skill's `tests.md`.

## iOS test gotchas

- With five tabs, the iOS 27 tab bar drops every tab button's accessibility identifier. Find a tab by position: `app.tabBars.firstMatch.buttons.element(boundBy:)`.
- An alert action is a button inside a button with the same identifier, so `app.alerts.buttons[id]` matches two elements and the tap fails. Use `.matching(identifier:).firstMatch`.
- An identifier on a broad feature container can replace the identifier of its only native action. Put control identifiers on the action itself, and a screen identifier on an inert heading. Native `Form` rows can be virtualized, so scroll before requiring an offscreen row.
- XCTest is itself an accessibility client, so an ordinary launch turns on the app's optional controls. Journeys that need them use `launchWithExtraAccessibilityTools()`. The settings journey sets the policy input with the Debug-only `-paeonia-scenario-assistive-technology none` or `active` argument. Do not set SwiftUI's `accessibilityEnabled` to false, which leaves the tree too sparse to navigate. These fixtures do not verify VoiceOver or Voice Control.
- The game simulations in `Games/Simulation/` and `Games/ExquisiteCorpse/Simulation/` need the 2 ms `Task.sleep` in their settle loop. With `Task.yield()` the seeds fail at once.
