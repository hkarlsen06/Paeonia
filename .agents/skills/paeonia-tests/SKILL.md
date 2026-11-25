---
name: paeonia-tests
description: When a Paeonia change needs a test and where it goes. Use when deciding whether to add a test, or when writing, fixing or deleting one.
---

# Paeonia tests

Most of the test weight sits on integration and end-to-end tests. Unit tests are a thin layer for pure logic. A test an agent writes for its own change mostly restates the agent's reading of the task, so it costs review time and rarely catches a real bug.

- Do not add tests unless the developer asks for them or a rule in the list below requires one. A behavior change alone does not need a new test.
- These changes need a test in the same change:
  - A new or changed public backend function gets a `convex-test` test that someone outside the couple, or without access, is refused.
  - A new cross-screen journey in an interactive local flow gets one UI test (`docs/developer-scenario-harness.md`).
  - A bug fix in the pure logic below gets a test that fails without the fix.
  - A new rule in the pure logic below gets a case in that logic's existing tests.
- Pure logic that keeps unit tests:
  - parsers and decoders of wire formats
  - date, calendar and time zone math, such as couple-local days, daylight saving and countdowns
  - entitlement, subscription, pricing and access rules
  - authorization checks and the privacy purge on sign-out, leaving and account deletion
  - sync, outbox, retry, merge, conflict and ordering logic
  - game rule engines and streak rules
- When a test is needed, write it at the highest layer that can catch the bug. A UI test in `ios/PaeoniaAppUITests/` drives a real journey through the production root. An integration test runs real components with a fake only at the network or OS boundary: backend `convex-test` tests in `backend/convex/*.test.ts`, or an iOS test that wires a real view model, repository and local store. Use a unit test only for the pure logic above.
- Do not write tests that check constants, copy, colors, layout numbers or default values, that repeat the implementation's formula, or that only assert a mock was called.
- Never delete, skip or weaken a failing test to get a green suite. Find out why it fails. If the behavior changed on purpose, update the test to the new behavior and say so in the handoff.
- Delete a test only when the developer asks for a cleanup or the code it covers is removed.

Backend test mechanics (fake timers, pushes, workpools, presence) are in the `paeonia-backend` skill's `tests.md`.
