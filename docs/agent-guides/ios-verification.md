# iOS verification

## Testing rules

The root [AGENTS.md](../../AGENTS.md#testing) says when a change needs a test. Agents do not add tests otherwise.

### Where tests go

- `ios/PaeoniaAppUITests/`: user journeys through the production root. Launch an interactive local flow with `app.launchEnvironment["PAEONIA_SCENARIO"] = "local-flow-<seed>"` and find controls by accessibility identifier, never by copy, so the tests pass in any language. Add an identifier to the control when it has none. `AccountJourneyUITests` and `PaeoniaAppUITests` show the pattern.
- `ios/PaeoniaAppTests/`: integration tests that wire a real view model, repository and local store with a fake only at the network or OS boundary, the two-phone game simulations under `Games/Simulation/` and `Games/ExquisiteCorpse/Simulation/`, and unit tests for the pure logic the root rules list.

Prefer the UI test when the bug would show on screen, and the integration test when it would show in what is stored or sent. A unit test of a view model's loading flag, banner text or animation timing catches nothing that the device check misses.

Optional-tool journeys use `launchWithExtraAccessibilityTools()` to turn those switches on. The settings journey models the input to Paeonia's optional-control policy with the Debug-only `-paeonia-scenario-assistive-technology none` or `active` argument. XCTest itself is an accessibility client, so its ordinary launch cannot establish a no-assistive-technology precondition. The scenario logs the unmodified system value and simulated value. Override only Paeonia's presentation input. Setting SwiftUI's global `accessibilityEnabled` to false leaves the tree too sparse for XCTest navigation. These fixtures do not run or verify VoiceOver or Voice Control. Actual Dynamic Type checks still use the device preference and UIKit precondition.

XCUITest on iOS 27 has these quirks:

- With five tabs, the system tab bar drops every tab button's accessibility identifier, whichever tab API sets it. Find a tab by position: `app.tabBars.firstMatch.buttons.element(boundBy:)`.
- An alert action is a button inside a button with the same identifier, so `app.alerts.buttons[id]` matches two elements and the tap fails. Use `.matching(identifier:).firstMatch`.
- An identifier on a broad feature container can replace the identifier of its only exposed native action. The Consensio Lock and drawing-game Done journeys reproduced this. Put control identifiers on the actual action and screen identifiers on an inert heading when needed. Native Form rows can also be virtualized, so scroll before requiring an offscreen row to exist.

### Dead ends in test speed

Each of these cost a 3 to 10 minute test run to learn. Don't retry them.

- `-parallel-testing-enabled YES` clones the shared simulator, even with one worker, and was slower anyway, because almost every unit test is `@MainActor`. The test wrapper passes `-parallel-testing-enabled NO`, so never run `xcodebuild test` without it.
- The 2 ms `Task.sleep` in the game simulations' `pump()` is needed. With `Task.yield()` the seeds fail at once.
- Simulation seeds run 4 at a time (`SimReport.play`). With 10 or more at once the main actor starves and Draw & Guess seeds fail falsely.
- If xcodebuild hangs after "Executed N tests", the simulator the run used is in a bad state. Take it with `scripts/lock acquire "<name>"`, then `xcrun simctl shutdown` and `boot` it.

## Build and test commands

Agents build, run tests and drive the app themselves to prove a change works. Work in your thread's worktree, which [Development Defaults](../../AGENTS.md#development-defaults) says how to get, and run every build and test through the wrappers below.

Before you queue a build or a test run, run `scripts/app-typecheck`. It type-checks the app files your worktree changed from `main` against the whole app target, in about 15 seconds and outside the build queue. Name files to check only those, or pass `--all` to check every app file in about a minute. Use `--all` after you change a signature, because the default reports errors only in the files it checks. It needs a build, passed or failed. A worktree that has never built borrows the newest build of another worktree with the same packages and names it on its first line, so a new worktree can check before its first build. It skips files outside the app target, such as tests. A String Catalog key you added works at once. A new image or color gets its symbol at the next build of this worktree.

To fix a compiler warning or error that reading the code can't settle, reproduce it in a small standalone file and run `scripts/swift-typecheck <file>`. It uses the app target's Swift settings and finishes in seconds. Try candidate fixes in the same file.

For anything a real device shows better than a simulator, use the developer's iPhone or iPad as [Testing on the developer's iPhone and iPad](devices.md) describes. Drive the app on the shared simulator to see a change that shows on screen, such as a layout, animation, or navigation change. Physical unit tests use only the approved spare selected by `ios-agent`; keep UI scenarios and fixtures on the simulator. [Devices And Simulators](../../AGENTS.md#devices-and-simulators) names the simulators to use. To see a screen that a developer scenario shows, run `scripts/scenario-screenshot <scenario-id> --out <name.png>`. It builds, takes a simulator, launches the scenario, saves the screenshot in `~/agent-shots/paeonia/<date>-<worktree>/` and gives the simulator back. For a change to something already on screen, run it with your change stashed and again without it, as `--out before.png` and `--out after.png`, for a before and after. A change that only adds something needs only the after image. Embed images from that folder, not from `/tmp` or the worktree, which a restart or a settled thread deletes. Add `--ipad` to run the scenario on the shared iPad instead of an iPhone, and `--landscape` to turn the iPad on its side first. Turning takes about 25 seconds, and a run that finds the iPad already facing the right way skips it. Add `--duo` to run it on the shared iPhone Duo unfolded, where the app gets a 951 by 669 point window, and `--fold closed` or `--fold half-open` to fold it first. Closed, the app gets the 466 by 678 point outer screen. Folding a running Duo shut turns both screens off, as a real one sleeps, so `--fold closed` restarts it instead, which takes about 5 seconds, unless it is already closed. Half-open, the system splits the inner screen at the hinge. The script screenshots the screen that is lit. To fold the Duo while you drive it by hand, hold its lock and run `scripts/sim-fold "$SIM" <closed|half-open|open>`, then take a new snapshot, because taps placed before a fold land in the wrong place after it. `closed` restarts a simulator that is not already closed, so launch the app again and open the Device panel again after it. `scripts/scenario-record` takes the same options. To see how a change moves, run `scripts/scenario-record <scenario-id>`, which [Checking how a change moves](#checking-how-a-change-moves) describes.

Run the iOS tests that cover your change. Backend tests are fine to run any time.

Run these wrappers from the repository root:

```bash
./scripts/xcode-build-agent.sh
./scripts/xcode-test-agent.sh
```

`xcode-test-agent.sh` runs only the unit tests. Add `--ui` to run the UI tests too, or pick tests with `-- -only-testing:<target>/<suite>`.

The Mac's `ios-agent` controller queues builds and tests across repos. [Development Defaults](../../AGENTS.md#development-defaults) describes the queue, and `ios-agent status` shows who builds and who holds each simulator. Its source is `scripts/ios-agent`, and a change installs itself when it lands on `main` (`./scripts/ios-agent install-user` does it by hand, after `scripts/test-ios-agent.py` passes). On a new Mac, run `sudo install -m 755 ~/.local/lib/ios-agent/xcodebuild ~/.local/lib/ios-agent/xcrun /usr/local/bin/` and keep `/usr/local/bin` before `/usr/bin` in `PATH`. Absolute Xcode binaries and builds from the Xcode app bypass the queue.

The `no.hkarlsen.ios-agent` launch agent shuts down an extra shared simulator after five minutes without a reservation, or at once under critical memory pressure. Its log is `~/Library/Logs/ios-agent.log`.

`XCODE_BUILD_AGENT_ACTION=build-for-testing ./scripts/xcode-build-agent.sh` also compiles the test targets. The pre-push hook runs it when Swift files change. CI runs it with `XCODE_BUILD_AGENT_FAIL_ON_WARNINGS=1`, so any compiler warning fails the iOS job.

The project compiles with `MemberImportVisibility`, so a file that uses a member from PencilKit, StoreKit, SwiftData or a similar module must import that module itself. `@testable import PaeoniaApp` does not bring it in. After a bulk trim of Swift files, put back any import removed from a file that still exists, look for orphaned attributes such as a `@Test(arguments:)` with no function under it, and run `build-for-testing`. SwiftLint catches neither. When you pipe a wrapper's output, use `set -o pipefail`: the wrapper prints `STATUS: FAILURE`, but the pipe still exits 0.

`scripts/lock` has one machine-wide lock per simulator, in `/tmp/agent-locks`, and Tidex's `scripts/lock` takes the same locks. [Devices And Simulators](../../AGENTS.md#devices-and-simulators) says how to drive one by hand.

`xcode-test-agent.sh` builds for testing in the build queue, then tests. A test run does not wait in the build queue, so one agent tests while another compiles. Test runs on the same phone wait for each other. A wrapper that waits prints its place in line or the holder of the simulator. A waiting run that a tool timeout ends keeps its place for 15 minutes, so start it again. The last line is `SUMMARY: ...` with `queued`, `compiled` and `tested` times, and `--json` puts the same fields in JSON. `XCODE_TEST_AGENT_DESTINATION` set explicitly stays authoritative.

### Signing a simulator in

The app offers Apple, Google and email code sign-in. The test couple lives on the development Clerk instance, which only local backends trust, so start `scripts/local-backend` in your worktree, then build and install the app from that worktree. To sign the simulator into one of the two test accounts, run:

```bash
scripts/sim-sign-in "<simulator name or UDID>" <first|second>
```

`first` is Shared and `second` is Panci, the test couple. `scripts/local-backend` runs `scripts/test-couple`, which creates them, onboards them with a photo, gives Shared a test grant and pairs them. The session stays in the simulator's keychain, so this is needed once per simulator. Add `--reset` to switch a simulator to the other account.

### Testing a branch's backend changes

Never deploy a branch to `api.paeonia.no`. Test it end to end against a local backend started from its own worktree:

1. Run `scripts/local-backend` from the worktree root and keep it running. It writes the untracked `ios/local.xcconfig`, which points Debug builds of this worktree at the local backend. [backend/AGENTS.md](../../backend/AGENTS.md#testing-a-branch-on-a-local-backend) has the details.
2. Take a simulator for the whole session with `SIM="$(scripts/lock acquire simulator)"`, then build the Debug app from this worktree and install it on `"$SIM"`. The backend URL is fixed at build time, so a build from another worktree or from before step 1 still talks to `api.paeonia.no`. Run `xcrun simctl uninstall "$SIM" no.paeonia.app` first when the app last ran against a different backend. Do not erase the simulator.
3. Sign in with `scripts/sim-sign-in`.

Delete `ios/local.xcconfig` and rebuild to point the worktree's Debug builds back at `api.paeonia.no`.

### Checking how a change moves

A screenshot looks the same whether a change animates or cuts. Record the scenario instead:

```bash
scripts/scenario-record <scenario-id> [--out <dir>] [--then '<command>'] [--seconds <n>] [--wait <n>] [--no-build]
```

It builds, takes a simulator, installs, records the screen and uninstalls, like `scripts/scenario-screenshot`. It then prints one line for each stretch of change in the recording, in time order, and the output folder last:

```text
action ran from 0.08 to 5.69 s
1  5.74-6.11 s  MOTION  0.38 s over 21 changed frames, 2% of the screen, box x=72 y=283 1074x1025, longest gap between frames 28 ms
```

- `MOTION` is change spread over several frames. The line gives its duration, its frame count and the box that changed. A `JUMP` note names one frame that changed far more than the frames around it.
- `CUT` is a change between two frames with nothing in between. A missing animation shows as a `CUT`. A `MOTION` that `starts ... after the cut` in the line above is a snap followed by a glide, or a screen that appeared and then animated.
- `FLASH` is a change that went back within a few frames.

The lines say what the recording shows. A `CUT` is a bug only where the screen should have animated, so compare the lines with what you meant to build.

**An animation that plays when the screen opens.** Run the command with no `--then`. It records the launch for 20 s, so the first lines are the system's launch animation, the launch screen and the scenario appearing. Your motion is among the last lines.

**An animation that follows a tap.** The tap tool is bound to one simulator, so hold that simulator for the whole session:

1. Take a simulator with `SIM="$(scripts/lock acquire simulator)"` and open it with `device_open`.
2. Run one command with the returned `agent-device`, such as `open com.apple.Preferences`. Its first command on a simulator can take a minute, and a tap sent then may not land.
3. Run `scripts/scenario-record <scenario-id> --then "<agent-device> open no.paeonia.app && <agent-device> press 'id=\"<accessibility-identifier>\"'"`. It waits until the scenario is on screen and still, starts recording and runs the command. Tap by the control's `accessibilityIdentifier` where it has one. Otherwise `press <x> <y>` takes points, which are the screenshot's pixels divided by 3. The `action ran` line says when the command ran, and your motion is the line after it. When nothing follows it, the tap did not land.
4. Repeat step 3 for the before and after. The script leaves a simulator you already held with you. Close the device and run `scripts/lock release simulator` when you are done.

`--then` refuses to run when the worktree holds no simulator. A lock the script took itself could be a different simulator from the one your tap tool is open on, and the tap would then land on another agent's screen.

**Before and after.** Run it with your change stashed and again without, with a different `--out`, and quote both lines. `--no-build` reuses the last build for another recording of the same code. A recording takes 30 to 90 s without the build.

The output folder holds `recording.mp4` and two kinds of picture. Read them when a line does not settle the question:

- `segment-<n>.png` shows the real frames of line `n`, left to right.
- `segment-<n>-slit.png` is a slit-scan of a `MOTION`. It takes one strip of pixels along the path of the motion from every frame and lays the strips side by side in time order, so position against time shows as a curve. An ease bends at both ends, a constant speed is a straight line, and a jump is a break in the curve.

Limits:

- A recording launches the scenario with `-paeonia-scenario-assistive-technology none`. A tap tool is an accessibility client, and without the argument the app would add its optional controls to the screen while you record.
- The comparison uses brightness, so it misses a change of colour at the same brightness, and a fade fainter than about two brightness levels per frame.
- A change smaller than 0.05% of the screen in a frame counts as video noise. The report says how many frames it ignored, and a small spinner is among them.
- The simulator's frame gaps do not show how a phone performs. Measure dropped frames on a device, as [Launch performance and colour](#launch-performance-and-colour) describes.
- `recordVideo` writes a frame only when the screen changes. If you analyse `recording.mp4` yourself, use the real frame times (`ffprobe -show_entries frame=pts_time`), because `fps=` resampling invents timing. Grey rectangles on a still view are recorder artifacts.

### Checking alignment

The `gridlines` skill's alignment pass runs on the app through `scripts/scenario-gridlines [<scenario-id>...]`. Without ids it captures every developer scenario, which takes about an hour, so pass the ids your change shows. An id such as `settings@Notifications` opens the scenario and taps the element whose label starts with Notifications before the capture. For each screen it saves the screenshot, the accessibility frames and `guides.png` with the lines drawn, in `.gridlines/<id>/`, and prints the lines it found and each MISS, an item 2 to 6 points off a line that at least three rows share. It measures ink, not frames, so check a miss in `guides.png` before acting on it. It cannot see a card that only its pixels show, and it skips a scenario that never stops animating. `--no-capture` measures the last capture again, and `--ipad` captures on the shared iPad into `.gridlines-ipad/`.

### Launch performance and colour

- Simulator launch traces overstate CPU cost. dyld_sim adds about 1.5 s, and Swift conformance scans look expensive. Judge launch speed only from a device run the developer asked for: a Release build, temporary `os_signpost` points of interest that you don't commit, and `xcrun xctrace record --template "App Launch" --instrument "Points of Interest" --device <udid> --launch -- no.paeonia.app`. Adding the HTTP Traffic instrument hangs the recording. To see dropped frames in the launch intro, record the same way with `--template "Animation Hitches"` and read its `hitches` table.
- Measure CPU from the time-profile table with `@record-waiting-threads='0'`, since the other one counts blocked time. Its rows carry a 1 ms weight even when the run sampled every 5 ms, which xctrace reports as `requested sampling period (1000000ns) differs from configured (5000000ns)`. Multiply the sample count by the real gap between samples instead of summing weights, and prefer runs that sampled every 1 ms, since 5 ms runs read about a third higher.
- Check that each trace's `life-cycle-period` table shows `Foreground - Active` for the whole recording. A phone that locks or runs another app's tests during a run leaves the foreground early, and that run measures something else.
- The app keeps the Convex token from Clerk in the keychain for its 15 minutes (`ConvexTokenStore`). A launch within that time sends it without asking Clerk. To measure a launch that fetches a new token, wait 15 minutes after the last run, or sign out and in.
- On the simulator, the first 1 to 3 s of a cold launch show a SplashBoard snapshot from the app container. It holds sRGB pixels tagged as Display P3, so the plum and petals look more saturated until `LaunchExperienceView` draws. The `LaunchBackground` asset is not what you see, so don't fix that colour jump in the assets.
- On a device, widget pushes reload widgets only with Settings > Developer > WidgetKit Developer Mode on. Ask the developer to turn it on before blaming code. `log collect` from the phone fails over the CoreDevice tunnel, but `xcrun devicectl device copy from --domain-type appGroupDataContainer --domain-identifier group.no.paeonia.app` reads `Library/Preferences/group.no.paeonia.app.plist`.

### Refreshing the launch order file

The Release app links with `ios/Scripts/launch.order`, which lists the functions a cold launch runs so the linker places them together and the device loads fewer pages at launch. The list goes stale as code changes. A symbol that no longer exists is ignored without a warning, and a new launch function only loses the benefit. Refresh it after large launch-path changes with `ios/Scripts/generate-launch-order-file.sh`. It builds an instrumented Release copy, runs it on `Shared iPhone` while holding that simulator's lock, and puts the previously installed app back. The simulator must be signed in to a paired account. The script takes several minutes and needs no test run.

### Toolchain

The wrappers select Xcode through `scripts/lib/paeonia-xcode.sh`: `DEVELOPER_DIR` when it is set, otherwise the installed Xcode with the newest iOS SDK, at least 27.0. They set `DEVELOPER_DIR` for their own process and do not change the global Xcode selection. Below SDK 27.3 the build leaves out the custom Siri tools, and the wrappers say so (`ios/SiriAI.xcconfig`). Once a stable or release candidate Xcode with SDK 27.3 is installed (one without `Contents/Resources/BetaVersion.plist`), they ask for the `SIRI_AI` gate to be deleted. Xcode 26.5's `actool` crashed while compiling the Icon Composer icon at `ios/PaeoniaApp/Resources/AppIcon/paeonia_app.icon` with `attempt to insert nil object from objects[0]`. If that error comes back, the toolchain is too old. Do not replace the layered `.icon` with a flat `AppIcon.appiconset` PNG. A flat PNG once had a transparent background and showed black in dark mode. `ASSETCATALOG_COMPILER_APPICON_NAME` stays `paeonia_app`.

Use `swiftlint --quiet` for focused Swift lint checks. Lint does not establish compilation or runtime correctness. Preserve useful wrapper diagnostics and report the actual verification result.
