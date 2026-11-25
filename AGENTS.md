# AGENTS.md

This file provides guidance to coding agents when working in the Paeonia repository.

## Project stage

Paeonia is in active development and has not launched. There are no users and no production environment. The hosted Convex backend at `api.paeonia.no` holds the developer's test data, and the only installed builds are the developer's own.

- Breaking changes are fine. Rename or remove backend functions, arguments, return fields, tables, and local storage formats when that makes the code better. Update every caller in the same change.
- Do not write backward compatibility code. That means no support for older app builds, no deprecated aliases, no dual-read or dual-write paths, no data backfills or migrations, and no fallbacks for old data shapes. If test data no longer fits, wipe or edit it.
- Deploying local `main` to `api.paeonia.no` with `scripts/deploy-backend` and editing its data for testing are pre-approved. Mention it in your summary. Test a branch on a local backend instead (`scripts/local-backend`).
- Where docs say "production" or "release", they describe the setup for the future App Store launch. They do not mean live users exist. `docs/mvp-release-checklist.md` tracks what must be true before launch.

The data-safety rules in this file are about how the app treats a user's content at runtime. They do not ask you to preserve today's test data.

## Project Overview

Paeonia is an iOS-first private relationship app for couples who want to feel close through distance. The product should prioritize reliability, polish, privacy, local-first behavior, and small daily rituals.

Subscription model:

- Paeonia has no free tier. A couple uses the app only while one partner has an active subscription (or a grant). Without one, the app shows the paywall and nothing else.
- One subscription covers both partners. The invited partner joins through the inviter's code without paying (`coupleHasEntitledMember` in `backend/convex/lib/access.ts`).
- Every feature is included in the subscription. Do not ask whether a feature should be free or premium, and do not add per-feature paywalls or feature limits for unpaid users.

Product constraints:

- Native iOS app built with SwiftUI.
- Static SvelteKit marketing/legal site deployed to Cloudflare Pages.
- Local-first persistence using the existing storage layer.
- Clear MVVM boundaries.
- Type-safe localization from the beginning.
- Shared daily prompts, memories, countdowns, widgets, respectful notifications, and couple pairing.
- Minimum deployment target is iOS 27.0.
- Auth uses Sign in with Apple, Google Sign-In and a 6-digit code sent by email for MVP. There is no separate sign-up page, passkey flow, password, or email magic link. A new email address gets its account by entering its first code. The production Clerk instance allows only Apple, Google and email codes, and `api.paeonia.no` trusts only it. Local backends (`scripts/local-backend`) trust the development Clerk instance instead, where the test couple from `scripts/test-couple` lives.
- Project setup stays nearly identical to Tidex. Discuss deviations with the user before making them.
- Localization must use Xcode String Catalog generated symbols from day one. Start with English and Norwegian Bokmal.

## Repository structure

`ios/` (app, widget, notification service extension, Siri call handler extension, tests, scripts), `backend/` (self-hosted Convex), `marketing/` (static SvelteKit site), `relay/` (Cloudflare Worker for live drawing), `docs/`, `scripts/`, `video/` and `design/`.

Use `paeonia.no` as the canonical public domain for marketing, support, legal pages, and universal links.
The backend is a self-hosted Convex deployment on the `one-s` server, with Clerk for auth. It is the only hosted deployment, and it holds test data. Hosted origins:

- `https://api.paeonia.no` is the Convex client API origin. Use it for all hosted client configuration.
- `https://actions.paeonia.no` is the Convex HTTP actions origin. It serves signed media URLs (`GET /media`) and Apple App Store server notifications (`POST /apple/server-notifications`).
- `https://convex.paeonia.no` is the Convex dashboard. It is reachable on the tailnet only.
- `wss://relay.paeonia.no/canvas` is the live drawing relay (`relay/`), a Cloudflare Worker with one Durable Object per couple.
- `https://relay.paeonia.no/map` is the map proxy, a route on the same Worker. The Us tab's map loads from OpenFreeMap through it.

Deploy and server access details are in [backend/AGENTS.md](backend/AGENTS.md).

Do not create placeholder directories or files unless they are needed for the current task.

## Agent Orientation

When the developer names a screen or tab the way users see it (Us, Chats, Games, More), look it up in `docs/implementation-map.md` before searching the code, because code names differ. The Us tab is `PairedHomeView`, which code calls Home. Consult it too when ownership is unclear or exploration would span the project. A known-file typo or narrow edit does not require a repository tour.

For release planning, use `docs/mvp-release-checklist.md`. Paeonia no longer uses a phase roadmap as the active execution plan; the checklist is the source of truth for what remains before MVP submission.

Keep `AGENTS.md` for durable rules and constraints. Put feature ownership maps, implementation slices, and command references in focused docs instead:

- `docs/implementation-map.md`: first stop for "which file owns this behavior?"
- `docs/mvp-release-checklist.md`: active MVP release-readiness checklist.
- `docs/marketing-app-contract.md`: public routes, Universal Links, Cloudflare static files.
- `docs/games-plan.md`: Games tab decisions and build plan. Read it before any games work, and update it in the same change when a games decision or design changes.
- `docs/calling-plan.md`: voice and video calling decisions and build plan. Read it before any calling work, and update it in the same change when a calling decision changes.
- `backend/AGENTS.md`: backend working rules, local commands, server access, and deploy steps.
- `.agents/skills/paeonia-questions/`: the `paeonia-questions` skill, required before writing, localizing, versioning or syncing questions.

## Agent Behavior Guidelines

### Parallel Agent Safety

The developer may run multiple agents in parallel in the same worktree.

- If you see unrelated changes, do not touch, revert, reformat, or clean them up.
- Treat unrelated diffs as owned by the user or another agent.
- Only modify files and hunks required for the task.
- If unrelated changes block the task, do the task in a worktree of its own. [Development Defaults](#development-defaults) says how to get one.
- After you revert your own experimental edit, check `git diff HEAD -- <file>`, not only `git diff`. Another agent may have staged the edit, and `git checkout <file>` then restores the staged copy and keeps it. If only your hunk is staged, `git restore --staged --worktree <file>`. If other hunks are staged too, remove your lines by hand.

### File Creation

- Prefer code changes and concise chat summaries over new documentation artifacts.
- Keep edits scoped to the requested work.

### Placeholder And Stub Behavior

- Do not wire up placeholder states for features that are not finished, such as a button that shows "Coming soon", a stub alert, an empty screen, or a no-op handler, unless we explicitly plan to ship the feature in that interim state.
- Such placeholders are not free: they get replaced with the real implementation during normal development before release, so the interim state becomes dead code the developer has to find and remove later.
- If a feature is not ready to wire up, leave it unwired rather than adding a fake destination. Prefer not adding the entry point yet, or stop and ask how the developer wants the unfinished feature surfaced.
- If a temporary placeholder is genuinely wanted, confirm that intent first, and only then add it.

### File size and splitting

There is no hard line limit, but a large Swift file is a design signal. Before adding to a substantial file, look for natural split points (feature subviews, style definitions, repository implementations, pure calculation logic, sync helpers, fixtures). Split only when it improves readability, ownership or testability. The pre-commit hook advises on large staged Swift files. Treat the advisory as a prompt to think, not a mandate.

### Product Copy Clarity

- All user-facing copy must be understandable to an ordinary 16-year-old.
- Avoid technical implementation wording in the UI.
- Do not expose internal terms like sync coordinator, entitlement, RLS, cron, JWT, pending mutation, backend, payload, tombstone, or migration to users.
- Translate technical state into human outcomes:
  - "Saved on this phone. We'll send it when you're online." instead of "Pending sync mutation."
  - "Your partner will see this when it finishes sending." instead of "Upload queued."
  - "You no longer have access to this relationship." instead of "Entitlement removed."
- Error messages must say what happened and what the user can do next.
- Only tell the user they are offline, or to check their connection, when the phone has no connection. Classify a thrown error with `PaeoniaFailure(error)` (`ios/PaeoniaApp/Shared/Utilities/PaeoniaFailure.swift`) and show connection copy only for `.offline`. A server error, a missing function, a refusal or a timeout may happen on a working connection, so their copy says something went wrong and to try again later. A full screen that says only that also shows `PaeoniaSupportLink`, so the user has somewhere to go when waiting doesn't help. `PaeoniaLoadFailureView` does both for a screen that could not load.
- If a phrase sounds correct to an engineer but awkward for a normal teenager, rewrite it.

- Before writing, seeding, localizing, or versioning couple/daily questions, use the `paeonia-questions` skill. Questions are authored by Paeonia, not by either partner, and must not sound like they came from the partner.

### Git

- Do not include `Co-Authored-By` lines in commit messages.
- Commits must always be signed. Never disable commit signing.
- If commit signing fails, stop and report the signing failure instead of creating an unsigned commit.
- Before committing, inspect the full diff and write a commit message that describes the meaning of the change.
- Commit with an explicit pathspec: `git commit -m "..." -- <your files>`. Other agents stage their own files in the same checkout, and a plain `git commit` takes everything staged. Check `git status --porcelain` for staged entries that aren't yours.
- Group a piece of work into at most about three logical commits, for example backend, iOS and tests. Squash checkpoint commits before you hand back, but only commits not on `origin` yet (`git log origin/main..HEAD`). Other agents commit on local `main` too. If one has committed on top of yours, add a separate commit instead of rebasing under theirs, because a rebase rewrites their SHAs.

## Development Defaults

- Run commands from the repository root unless explicitly stated otherwise.
- Work in your thread's T3 worktree. T3 makes it when the thread starts and removes it when the developer settles the thread, so leave it and its branch in place after you land. A thread on the project root (`t3_worktree_status` reports `attached: false`) moves into a T3 worktree with `t3_worktree_handoff` before its first edit. T3 cannot see a worktree made with `git worktree add`, so nothing removes it. Make one only outside T3, at `~/repo/Paeonia-worktrees/<name>`, and remove it and its branch after you land. Each landing on `main` deletes the merged branches that no worktree has checked out (`.githooks/post-merge`).
- Size the check to what the change can break, run the tests that cover it, and then follow the global "Landing changes" instructions to rebase and fast-forward local `main` before handing back. [Testing](#testing) says when a change needs a new test. Every screenshot and recording builds the app in the one queue that all threads share, and a fresh worktree compiles the whole app, so the before image of one copy change took 17 minutes and held up a calling thread behind it.
  - Copy, translations, comments and docs need no build, simulator or screenshot. Edit the catalog with `scripts/xcstrings-set`, which validates it, read the entries back with `scripts/xcstrings-get <key>`, and quote the old and new text in both languages in the final response. When the change renames a key or changes its arguments, the Swift callers change too, so run `scripts/app-typecheck`. Take one after screenshot only when longer text lands in a one-line control, such as a button, chip or tab title, where it could be cut off.
  - A small visual fix to one view, such as spacing, a color, a corner or an icon, gets one after screenshot (`scripts/scenario-screenshot <scenario-id>`).
  - A change to something already on screen, such as a moved layout or a redesign, gets before and after screenshots of the same screen and state. A change that only adds something, such as a new screen, control or badge, and leaves what was there as it was, gets only the after screenshot. Capture the before image before editing, then capture the after image with the change running. When the developer has already sent a screenshot of the screen as it is now, use it as the before image and capture only the after image. Copy theirs into the same `~/agent-shots/paeonia/` folder so it stays visible. Take both in the worktree you edit, with the change stashed if it is already there, because a second worktree compiles the whole app from scratch. Save both under `~/agent-shots/paeonia/`, where `scripts/scenario-screenshot` puts them, because an image embedded from `/tmp`, a scratchpad or a worktree goes blank after a restart or once the thread is settled. Embed every screenshot in the final response, labeled "Before" and "After" when you have both, using Markdown image syntax and absolute file paths. File links or descriptions alone do not count.
  - A change to how something moves, such as an animation, a transition, or content that appears, leaves or changes place, also gets a recording, because a screenshot looks the same whether a change animates or cuts. Run `scripts/scenario-record <scenario-id>` before and after (only after, for a control that is new), and quote in the final response the lines it prints for the motion you changed. [Checking how a change moves](docs/agent-guides/ios-verification.md#checking-how-a-change-moves) says how to read them and how to tap while it records.
  - A change to what a screen does, such as where a control leads or what it saves, gets driven on the simulator when no test covers it.
- In a thread that runs helpers (subagents or delegates), one agent uses Xcode and the simulators: the main agent, or one verifier it names. Every Xcode build on this Mac waits in one queue, so a build per helper makes every agent wait. A helper checks its change with `scripts/app-typecheck`, `scripts/swift-typecheck`, `swiftlint --quiet` and the backend tests, commits, and reports what it left unchecked. It runs no Xcode wrapper, `scripts/scenario-screenshot`, `scripts/scenario-record` or simulator unless its brief says so. The main agent brings the helpers' commits together one helper at a time, builds and tests once, drives the simulator, captures the screenshots, and sends each finding to the helper that owns that code.
- Run Xcode builds and iOS tests through `./scripts/xcode-build-agent.sh` and `./scripts/xcode-test-agent.sh`, on the destinations that [Devices And Simulators](docs/agent-guides/simulators-and-locks.md) allows. Before you queue a build or a test run, run `scripts/app-typecheck`. It checks the app files your worktree changed against the whole app in about 15 seconds, outside the queue, so a compile error costs seconds instead of a trip through the queue. A worktree that has never built borrows another worktree's build, which adds about 15 seconds, and `--all` checks every app file in about a minute, which a changed signature needs. To settle a compiler warning or error, reproduce it in a small file with `scripts/swift-typecheck`, which finishes in seconds.
- `ios-agent`, the controller for this Mac, queues compiles from every repo first come, first served, with six jobs and lower CPU priority. `ios-agent status` lists who is building, who waits and who holds each simulator. A build or phone test run that holds its queue for more than 30 minutes while others wait is stopped and exits 124. The user can override `XCODE_AGENT_JOBS` and `IOS_AGENT_HOLD_LIMIT_MINUTES`.
- Run a wrapper in the foreground with a 600000 ms timeout. That is how you wait for a long run, so do not write `sleep` loops to poll one. The wrapper's last line is a summary such as `SUMMARY: SUCCESS queued=312s compiled=95s tested=140s simulator="Shared iPhone 2"`, where `queued` is the time it waited for other agents and for a simulator to boot. While it waits it prints lines such as `queued for build: position 2 of 3; running now: Tidex/t3-1a2b3c build since 14:02:10`. Let it wait. If a tool timeout ends a waiting run, start it again within 15 minutes and it rejoins the queue at its old place.
- Run backend tests (`npm test` and `npm run typecheck` in `backend/`) whenever they help. They run in memory and touch no simulator.
- The pre-commit hook runs SwiftLint on your staged Swift files and `scripts/check-repo-rules.mjs` on everything staged. That script checks rules that span the backend, the relay, the app and the site, and `bun run lint` runs it too. In the handoff, say what you ran and what it showed. Leave a check to the developer only when it requires an unavailable device or a manual action.
- See [iOS verification](docs/agent-guides/ios-verification.md) for where each kind of iOS test lives and the wrapper commands.
- Avoid verbose command modes unless the extra output is needed to debug the issue.
- Use `rg` for searching text or files when available.
- Prefer existing project patterns over introducing new abstractions.
- Keep business logic out of SwiftUI view bodies.
- Use Tidex's project setup as the default template. Do not introduce a generated Xcode project, alternative build system, different package manager, or different deployment workflow without first discussing the tradeoff with the user.
- The Xcode project uses filesystem-synchronized groups (`PBXFileSystemSynchronizedRootGroup`), so new `.swift` files under synchronized source folders are auto-included. Do not edit `project.pbxproj` just to add those files.
- Install local hooks with `./scripts/install-git-hooks.sh` after cloning if they are not already active.
- When Xcode shows errors that a clean build of the same commit does not, such as "Cannot find X in scope" for a type in the same module, the cache is stale. Check that no `xcodebuild` is running, delete `~/Library/Developer/Xcode/DerivedData/Paeonia-*` (and `ModuleCache.noindex` if needed) yourself, and say so. Do not hand the developer a Clean Build Folder step.
- When a change needs external setup, make a script or `scripts/deploy-backend` do it idempotently, as `scripts/ensure-clerk-jwt-template` does for the Clerk JWT template. Do not add a step the developer must remember to the checklist or the handoff. Leave a manual step only when it needs the developer, such as DNS, credentials or a purchase, and say why.

## Rules a check enforces

Each rule below fails a command when broken, so it needs no reminder. When the developer corrects the same mistake twice, add a row here with the check that catches it: a structure that makes it impossible first, then a type, then a check whose error names the fix, and prose only for a judgment call. Prove the check fails on the past mistake before you add the row.

| Rule | Enforced by |
|---|---|
| A public mutation comes from `lib/functions.ts`, which rate limits it | `scripts/check-repo-rules.mjs` |
| Every game kind exists in the backend, the relay and the app | `scripts/check-repo-rules.mjs` |
| No text a person reads says "Connect Four" | `scripts/check-repo-rules.mjs` |
| Copy that blames the connection shows only for `PaeoniaFailure.offline` | `scripts/check-repo-rules.mjs` |
| The first day question (`FIRST_DAY_QUESTION_KEY`) names an active, text-only system question | `scripts/check-repo-rules.mjs` |
| The paywall's trial reminder day, `TERMS_VERSION` and the Licences screen match their sources | `scripts/check-repo-rules.mjs` |
| iOS 27.3 code sits inside `#if SIRI_AI`, so Xcode 27.2 still builds the app (`ios/SiriAI.xcconfig`) | `scripts/check-repo-rules.mjs`, and CI's build on the runner's Xcode |
| Every table is exported or excluded with a reason in "Download my data" | `TABLE_EXPORTS`'s type and `backend/convex/lib/dataExportRegistry.test.ts` |
| Account deletion clears every profile column but the tombstone's | `clearedForAccountDeletion` in `backend/convex/lib/profiles.ts` reads the columns from `schema.ts` |
| A partner's name reaches a viewer through `nameForViewer` | `backend/convex/partnerNames.test.ts` |
| A partner's time zone reaches a viewer through `shownPartnerTimeZone`. Files on the guard's allow-list, such as `letters.ts`, are trusted with the stored zone and need review | `backend/convex/partnerTimeZones.test.ts` |
| No sync run writes during a privacy purge, and no write waits once the phone is online and idle, within the model's bounds | `scripts/models/sync-scheduler.mjs` in CI, kept true to the Swift by the `sync-scheduler-model` skill |

The pre-commit hook runs `check-repo-rules`. CI's Smoke workflow runs it and the sync scheduler model, and the Backend workflow runs the backend tests.

## Testing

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

## Devices And Simulators

Read [docs/agent-guides/simulators-and-locks.md](docs/agent-guides/simulators-and-locks.md) before driving simulators, acquiring locks, or running physical device tests. Key hard rules:

- Never sign a simulator into a real account on `api.paeonia.no`; use `scripts/local-backend` with the test couple.
- Never download simulator runtimes. Acquire shared simulators (`Shared iPhone`, `Shared iPad`, `Shared iPhone Duo`) through `scripts/lock acquire`, close T3 `device_close` before `scripts/lock release`, and hold the lock only around commands that use the simulator.
- The developer's connected iPhone and iPad are approved for testing through `scripts/devices` ([docs/agent-guides/devices.md](docs/agent-guides/devices.md)).

## Task-specific guidance

Read only guidance relevant to the change. Commands and source paths in these documents use the repository root unless stated otherwise.

- Native iOS work: [ios/AGENTS.md](ios/AGENTS.md).
- Backend, Clerk auth, or iOS auth/RPC integration: [backend/AGENTS.md](backend/AGENTS.md). Keep the explicit authorization checks. Change function contracts freely, and update the iOS callers in the same change.
- App Store metadata or screenshot uploads: [ASC workflow](ios/app-store/README.md).
- Marketing routes or deployment, App Store listing text, screenshots, or other marketing copy: [marketing/AGENTS.md](marketing/AGENTS.md).
- The Paeonia film, which is the promo video and the App Store app preview: [video/README.md](video/README.md). It says which part to render again for each kind of change.

## Product-Specific Quality Bar

Paeonia handles private relationship content. Treat reliability and privacy as core product requirements.

- Never silently drop user content.
- The app must not destroy a user's local data except through an explicit user action, such as deleting content, leaving the relationship, or signing out. This rule is about runtime behavior. It does not require migration code for storage format changes during development.
- Make delete/export/privacy flows explicit and testable.
- Be careful with notification content; avoid exposing sensitive relationship content on locked screens without a clear setting.
- The app icon badge counts only things that wait for this person (`badgeCountsForUser` in `backend/convex/lib/badges.ts`). Reminders, streaks and the trial notice never count. The developer wants badges, so keep `.badge` in the push authorization request.
- Usage statistics (PostHog) are off until the user says yes, because two legal reviews found on-by-default unlawful under ekomloven § 3-15. Session replay and GeoIP stay off.
- Onboarding delivers real value instead of explaining the app. Every step makes something the couple sees or that feeds a widget or ritual. The person who starts the couple makes things before their partner joins (start date, first drawing, first answer), and the joining partner unwraps them. Keep the joiner's path short and about their partner. A joiner with a code never sees the paywall. Do not add intro carousels or ask for the partner's location.
- Prefer forgiving streak rules over punitive engagement mechanics.
- Make timezone behavior explicit for couple-shared rituals.

## Writing style

Before writing or editing docs, comments, release notes, or user-facing copy, read [docs/agent-guides/writing-style.md](docs/agent-guides/writing-style.md) and cut AI tells from all prose.
