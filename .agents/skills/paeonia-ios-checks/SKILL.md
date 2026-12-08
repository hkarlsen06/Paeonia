---
name: paeonia-ios-checks
description: How much to check a Paeonia change and how to run the checks. Use before an Xcode build, iOS test run, screenshot, recording, or any simulator or device use.
---

# Paeonia iOS checks

Build and test only through `scripts/xcode-build-agent.sh` and `scripts/xcode-test-agent.sh`, run from the repository root. Every agent on this Mac shares one Xcode queue, so size the check to what the change can break.

## Pick the check

- A small visual fix to one view, such as spacing, a color, a corner or an icon, gets one after screenshot (`scripts/scenario-screenshot <scenario-id>`).
- A changed screen gets Before and After screenshots of one state, from this worktree; an addition gets After. Capture Before before editing, or use a screenshot the developer sent of the screen as it is now. Embed them as Markdown images with absolute paths.
- A change to how something moves also gets `scripts/scenario-record <scenario-id>` before and after. Quote the lines it prints for the motion you changed.
- A change to what a screen does, such as where a control leads or what it saves, gets driven on the simulator when no test covers it.
- A call-screen change gets `scripts/call-sweep --quick`, and the full sweep before it lands. Look at its contact sheets too, because predicates miss what looks amateur.
- Copy, translations, comments and docs: see the `paeonia-copy` skill. No build.

## Run it

- Builds, tests and simulators share one queue with every agent on this Mac, so only the main agent (or its named verifier) uses them. A helper runs the fast checks that cover its change before it commits: `scripts/app-typecheck` or `scripts/swift-typecheck` for Swift, `swiftlint --quiet`, and the backend tests for backend code.
- Before you queue a build or a test run, run `scripts/app-typecheck`. It catches a compile error in about 15 seconds, outside the queue. Use `--all` after a signature change. Settle a compiler warning or error in a small file with `scripts/swift-typecheck`.
- Run the iOS tests that cover your change.
- Run a wrapper in the foreground with a 600000 ms timeout. Do not write `sleep` loops to poll one.
- When Xcode shows errors that a clean build of the same commit does not, such as "Cannot find X in scope" for a type in the same module, the cache is stale. Check that no `xcodebuild` is running, delete `~/Library/Developer/Xcode/DerivedData/Paeonia-*` (and `ModuleCache.noindex` if needed) yourself, and say so. Do not hand the developer a Clean Build Folder step.

## Simulators

Agents from every repo on this Mac share the simulators.

- Take a simulator with `SIM="$(scripts/lock acquire simulator)"`. Build first, and hold it only around the commands that use it.
- When you are done, close your T3 Device panel session with `device_close`, then run `scripts/lock release simulator`. Never close or take over the device session of an agent that holds the simulator's lock. Once you hold the lock, a session another agent left open on it is yours to close.
- Check a layout that can differ on wide screens with `scripts/scenario-screenshot <scenario-id> --ipad --landscape` and `--duo`.
- To clear app data, uninstall the app. Never erase a shared simulator. Never download simulator runtimes or platforms. If a shared simulator or runtime is missing, stop and ask the developer.
- A simulator outside the shared pool, which the App Store screenshots need, needs the developer's explicit, temporary exception. Shut that simulator down and restore the default policy afterwards.

## Devices

The developer's iPhone and iPad, and the spare DevPhone, are approved for testing through `scripts/devices` whenever they are connected. Read `docs/agent-guides/devices.md` before you use one.

When `scripts/lock status` shows both simulator slots held and your check needs no developer scenario, drive the DevPhone (`scripts/devices install devphone`, then `scripts/devices devphone ...`) instead of waiting for a slot.

`docs/agent-guides/ios-verification.md` covers signing a simulator in, recordings, alignment, launch performance and compiler gotchas.
