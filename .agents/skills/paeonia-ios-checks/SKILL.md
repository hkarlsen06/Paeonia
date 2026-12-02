---
name: paeonia-ios-checks
description: How much to check a Paeonia change and how to run the checks. Use before an Xcode build, iOS test run, screenshot, recording, or any simulator or device use.
---

# Paeonia iOS checks

Build and test only through `scripts/xcode-build-agent.sh` and `scripts/xcode-test-agent.sh`, run from the repository root. Every agent on this Mac shares one Xcode queue, and a fresh worktree compiles the app's own targets again (packages come from the shared compilation cache), so a build can wait behind several others. Size the check to what the change can break.

## Pick the check

- A small visual fix to one view, such as spacing, a color, a corner or an icon, gets one after screenshot (`scripts/scenario-screenshot <scenario-id>`).
- A change to something already on screen, such as a moved layout or a redesign, gets before and after screenshots of the same screen and state. A change that only adds something, such as a new screen, control or badge, gets only the after screenshot. Capture the before image before editing. When the developer already sent a screenshot of the screen as it is now, use it as the before image and copy it into the same `~/agent-shots/paeonia/` folder. Take both images in the worktree you edit, with the change set aside if it is already there, because a second worktree compiles the app again. Embed every screenshot in the final response with Markdown image syntax and absolute paths, labeled "Before" and "After" when you have both. File links or descriptions alone do not count.
- A change to how something moves, such as an animation, a transition, or content that appears, leaves or changes place, also gets a recording, because a screenshot looks the same whether a change animates or cuts. Run `scripts/scenario-record <scenario-id>` before and after (only after, for a new control), and quote the lines it prints for the motion you changed. `docs/agent-guides/ios-verification.md#checking-how-a-change-moves` says how to read them and how to tap while it records.
- A change to what a screen does, such as where a control leads or what it saves, gets driven on the simulator when no test covers it.
- A change to the call screen gets `scripts/call-sweep --quick` (about 5 minutes), or the full 450 cases (about 70 minutes) before it lands. It switches the `call-sweep` scenario through every pair of camera, hold, controls and place values, throws and taps the preview in each, checks the frames with `scripts/call-frames`, and leaves a contact sheet per pair of axes in `~/agent-shots/paeonia/<date>-sweep/sheets/`. Look at those too: predicates miss what looks amateur. `--shard i/n` splits the cases across n simulators, each taken by name with `scripts/lock acquire "<name>"` and given its own `AD` and `--out`; at today's machine load one simulator manages about 3 cases a minute.
- Copy, translations, comments and docs: see the `paeonia-copy` skill. No build.

## Run it

- In a thread that runs helpers (subagents or delegates), one agent uses Xcode and the simulators: the main agent, or one verifier it names. A helper checks its change with `scripts/app-typecheck`, `scripts/swift-typecheck`, `swiftlint --quiet` and the backend tests, commits, and reports what it left unchecked. It runs no Xcode wrapper, `scripts/scenario-screenshot`, `scripts/scenario-record` or simulator unless its brief says so. The main agent brings the helpers' commits together one at a time, builds and tests once, drives the simulator, captures the screenshots, and sends each finding to the helper that owns that code.
- Before you queue a build or a test run, run `scripts/app-typecheck`. It catches a compile error in about 15 seconds, outside the queue. Use `--all` after a signature change. Settle a compiler warning or error in a small file with `scripts/swift-typecheck`.
- `scripts/xcode-test-agent.sh` runs the unit tests. Add `--ui` for the UI tests too, or pick tests with `-- -only-testing:<target>/<suite>`. Leave `XCODE_TEST_AGENT_DESTINATION` unset, so the wrapper picks the simulator, or the approved spare phone for the few suites it allows there. Run the iOS tests that cover your change.
- Run a wrapper in the foreground with a 600000 ms timeout. Do not write `sleep` loops to poll one. Its last line is `SUMMARY: ...`, where `queued` is the time it waited for other agents and a simulator. If a tool timeout ends a waiting run, start it again within 15 minutes and it keeps its place. `ios-agent status` shows who builds, who waits and who holds each simulator. A run that holds the queue for more than 30 minutes while others wait is stopped and exits 124.
- When Xcode shows errors that a clean build of the same commit does not, such as "Cannot find X in scope" for a type in the same module, the cache is stale. Check that no `xcodebuild` is running, delete `~/Library/Developer/Xcode/DerivedData/Paeonia-*` (and `ModuleCache.noindex` if needed) yourself, and say so. Do not hand the developer a Clean Build Folder step.

## Simulators

Agents from every repo on this Mac share the simulators, and simulators that agents created once filled its disk.

- Take a simulator with `SIM="$(scripts/lock acquire simulator)"` and use the one it names (`scripts/lock --help`). Hold it only around the commands that use it, such as install, launch, recording and screenshots. Build first, without a simulator.
- When you are done, close your T3 Device panel session with `device_close`, then run `scripts/lock release simulator`. Never close or take over the device session of an agent that holds the simulator's lock. Once you hold the lock, a session another agent left open on it is yours to close.
- `Shared iPad` and `Shared iPhone Duo` are taken by name. Check a layout that could differ on a wide screen or across the fold with `scripts/scenario-screenshot <scenario-id> --ipad --landscape`, `--duo`, and `--duo --fold closed`. Fold a Duo you drive by hand with `scripts/sim-fold`, because the Device panel's `agent-device fold` fails on this Mac.
- To clear app data, uninstall the app. Never erase a shared simulator. Never download simulator runtimes or platforms. If a shared simulator or runtime is missing, stop and ask the developer.
- A simulator outside the shared pool, which the App Store screenshots need, needs the developer's explicit, temporary exception. Shut that simulator down and restore the default policy afterwards.
- Never sign a simulator in to a real account on `api.paeonia.no`. `docs/agent-guides/ios-verification.md#signing-a-simulator-in` says how to use the test couple.

## Devices

The developer's iPhone and iPad, and the spare DevPhone, are approved for testing through `scripts/devices` whenever they are connected. Read `docs/agent-guides/devices.md` before you use one.

When `scripts/lock status` shows both simulator slots held and your check needs no developer scenario, drive the DevPhone (`scripts/devices install devphone`, then `scripts/devices devphone ...`) instead of waiting for a slot.

`docs/agent-guides/ios-verification.md` covers recordings, alignment, launch performance and compiler gotchas.
