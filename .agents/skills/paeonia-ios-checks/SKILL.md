---
name: paeonia-ios-checks
description: How much to check a Paeonia change and how to run the checks. Use before an Xcode build, iOS test run, screenshot, recording, or any simulator or device use.
---

# Paeonia iOS checks

Build and test only through `scripts/xcode-build-agent.sh` and `scripts/xcode-test-agent.sh`, run from the repository root. Every agent on this Mac shares one Xcode queue, so size the check to what the change can break.

## Pick the check

- A changed screen gets one screenshot (`scripts/scenario-screenshot <scenario-id>`), embedded as a Markdown image with an absolute path. Name every scenario you need in one run (`scripts/scenario-screenshot <id> <id> <id> --out <folder>`), because they share one build and one install.
- A change to pure logic, such as game rules, parsing, dates or encryption, gets `scripts/logic-test <Suite>`. It runs on the Mac without the build queue or a simulator, and says so when a suite needs the app.
- A change to how something moves gets `scripts/scenario-record <scenario-id>` instead. Quote the lines it prints for the motion you changed.
- A change to what a screen does, such as where a control leads or what it saves, gets driven on the simulator when no test covers it.
- A call-screen change gets `scripts/call-sweep --quick`, and the full sweep before it lands. Look at its contact sheets too, because predicates miss what looks amateur.
- Copy, translations, comments and docs: see the `paeonia-copy` skill. No build.

## Run it

- Builds, tests and simulators share one queue with every agent on this Mac, so only the main agent (or its named verifier) uses them. A helper runs the fast checks that cover its change before it commits: `scripts/app-typecheck` or `scripts/swift-typecheck` for Swift, `swiftlint --quiet`, and the backend tests for backend code.
- Before you queue a build, run `scripts/app-typecheck`. It catches a compile error in seconds, outside the queue. The test wrapper runs it for you. Use `--all` after a signature change. Settle a compiler warning or error in a small file with `scripts/swift-typecheck`.
- Run the iOS tests that cover your change, with `-only-testing`. Run the full suite once, on the commit you are about to land, not after each fix. Put fixes together so one build checks them all.
- Run a full backend suite, a browser suite or another job that uses many cores as `ios-agent heavy <name> -- <command>`. Two run at once on this Mac.
- Run a wrapper in the foreground with a 600000 ms timeout. Do not write `sleep` loops to poll one. If it needs longer, start it with your tool's background option, which wakes you when it ends, and do other work or end your turn.
- When Xcode shows errors that a clean build of the same commit does not, such as "Cannot find X in scope" for a type in the same module, the cache is stale. Check that no `xcodebuild` is running, delete `~/Library/Developer/Xcode/DerivedData/Paeonia-*` (and `ModuleCache.noindex` if needed) yourself, and say so. Do not hand the developer a Clean Build Folder step.

## Simulators

Agents from every repo on this Mac share the simulators.

- Take a simulator with `SIM="$(scripts/lock acquire simulator)"`. Build first, and hold it only around the commands that use it.
- When you are done, close your T3 Device panel session with `device_close`, then run `scripts/lock release simulator`. Never close or take over the device session of an agent that holds the simulator's lock. Once you hold the lock, a session another agent left open on it is yours to close.
- For a change to the iPad or Duo layout, use `scripts/scenario-screenshot <scenario-id> --ipad --landscape` or `--duo`.
- To clear app data, uninstall the app. Never erase a shared simulator. Never download simulator runtimes or platforms. If a shared simulator or runtime is missing, stop and ask the developer.
- A simulator outside the shared pool, which the App Store screenshots need, needs the developer's explicit, temporary exception. Shut that simulator down and restore the default policy afterwards.

## Devices

The developer's iPhone and iPad, and the spare DevPhone, are approved for testing through `scripts/devices` whenever they are connected. Read `docs/ios/devices.md` before you use one.

When `scripts/lock status` shows both simulator slots held and your check needs no developer scenario, drive the DevPhone (`scripts/devices install devphone`, then `scripts/devices devphone ...`) instead of waiting for a slot.

`docs/ios/verification.md` covers signing a simulator in, recordings, alignment, launch performance and compiler gotchas.
