# iOS verification

The `paeonia-ios-checks` skill says how much to check and how to run builds, tests and screenshots. This guide covers the less common checks. Each script named here explains its options in `--help` or its header.

## Signing a simulator in

Never sign a simulator in to a real account on `api.paeonia.no`. End-to-end checks send pushes and write content. Start `scripts/local-backend` in your worktree (`backend/docs/hosted-deployment.md` describes it), build and install the Debug app from that same worktree, then run `scripts/sim-sign-in "$SIM" first` for Shared or `second` for Panci.

The backend URL is fixed at build time. A build from another worktree, or from before `scripts/local-backend` started, still talks to `api.paeonia.no`. Uninstall the app first (`xcrun simctl uninstall "$SIM" no.paeonia.app`) when it last ran against another backend. Never erase a shared simulator.

## Checking how a change moves

`scripts/scenario-record` prints one line for each stretch of change, in time order:

- `MOTION` is change spread over several frames. The line gives its duration, frame count and the box that changed. A `JUMP` note names one frame that changed far more than the frames around it.
- `CUT` is a change between two frames with nothing in between. A missing animation shows as a `CUT`. A `MOTION` that "starts ... after the cut" in the line above is a snap followed by a glide.
- `FLASH` is a change that went back within a few frames.

A `CUT` is a bug only where the screen should have animated, so compare the lines with what you meant to build. When a line does not settle it, open `segment-<n>.png`, which shows the real frames of line `n`, or `segment-<n>-slit.png`, which plots position against time for a `MOTION`. An ease bends at both ends, constant speed is a straight line, and a jump is a break in the curve.

Without `--then` it records the launch for 20 s, so your motion is among the last lines. To record an animation that follows a tap:

1. Take a simulator with `SIM="$(scripts/lock acquire simulator)"` and open that same one with `device_open`.
2. Run one command with the returned `agent-device`, such as `open com.apple.Preferences`. Its first command on a simulator can take a minute, and a tap sent then may not land.
3. Run `scripts/scenario-record <scenario-id> --then "<agent-device> open no.paeonia.app && <agent-device> press 'id=\"<accessibility-identifier>\"'"`. Tap by identifier where the control has one. Otherwise `press <x> <y>` takes points, the screenshot's pixels divided by 3. Your motion is the line after `action ran`. When nothing follows it, the tap did not land.
4. Close the device, then run `scripts/lock release simulator`.

Limits of the report:

- It compares brightness, so it misses a change of color at the same brightness and a fade fainter than about two brightness levels per frame.
- A change under 0.05% of the screen counts as noise, and a small spinner is among it.
- The simulator's frame gaps say nothing about how a phone performs. Measure that on a device (`devices.md`).
- If you analyse `recording.mp4` yourself, use the real frame times (`ffprobe -show_entries frame=pts_time`), because `fps=` resampling invents timing. Grey rectangles on a still view are recorder artifacts.

## Checking alignment

`scripts/scenario-gridlines <scenario-id>...` runs the `gridlines` skill's pass on the app. Without ids it captures every scenario, which takes about an hour, so pass the ids your change shows. It measures ink, not frames, so check a MISS in `guides.png` before acting on it. It cannot see a card that only its pixels show, and it skips a scenario that never stops animating.

## Launch performance and colour

- Simulator launch traces overstate CPU cost. dyld_sim adds about 1.5 s, and Swift conformance scans look expensive. Judge launch speed only from a device run the developer asked for: a Release build, temporary `os_signpost` points of interest that you do not commit, and `xcrun xctrace record --template "App Launch" --instrument "Points of Interest" --device <udid> --launch -- no.paeonia.app`. Adding the HTTP Traffic instrument hangs the recording. For dropped frames in the launch intro, record with `--template "Animation Hitches"` and read its `hitches` table.
- Measure CPU from the time-profile table with `@record-waiting-threads='0'`, since the other one counts blocked time. Its rows carry a 1 ms weight even when the run sampled every 5 ms, so multiply the sample count by the real gap between samples instead of summing weights. Prefer runs that sampled every 1 ms, since 5 ms runs read about a third higher.
- Check that each trace's `life-cycle-period` table shows `Foreground - Active` for the whole recording. A phone that locks or runs another app's tests leaves the foreground early, and that run measures something else.
- The app keeps the Convex token from Clerk for 15 minutes (`ConvexTokenStore`). To measure a launch that fetches a new token, wait 15 minutes after the last run, or sign out and in.
- On the simulator, the first 1 to 3 s of a cold launch show a SplashBoard snapshot that holds sRGB pixels tagged as Display P3, so the plum looks more saturated until `LaunchExperienceView` draws. The `LaunchBackground` asset is not what you see, so do not fix that colour jump in the assets.
- Refresh `ios/Scripts/launch.order` with `ios/Scripts/generate-launch-order-file.sh` after large launch-path changes. The linker ignores a missing symbol without a warning, so a stale file only loses the benefit.

## Compiler and toolchain gotchas

- The project compiles with `MemberImportVisibility`. A file that uses a member from PencilKit, StoreKit, SwiftData or a similar module imports that module itself, and `@testable import PaeoniaApp` does not bring it in. After a bulk trim of Swift files, put back any import removed from a file that still exists, look for orphaned attributes such as a `@Test(arguments:)` with no function under it, and run `XCODE_BUILD_AGENT_ACTION=build-for-testing ./scripts/xcode-build-agent.sh`. SwiftLint catches neither.
- CI builds with `XCODE_BUILD_AGENT_FAIL_ON_WARNINGS=1`, so any compiler warning fails the iOS job. SwiftLint does not establish that code compiles.
- When you pipe a wrapper's output, use `set -o pipefail`. The wrapper prints `STATUS: FAILURE`, but the pipe still exits 0.
- If xcodebuild hangs after "Executed N tests", the simulator it used is in a bad state. Take its lock with `scripts/lock acquire "<name>"`, then shut it down and boot it.
- Do not replace the layered `ios/PaeoniaApp/Resources/AppIcon/paeonia_app.icon` with a flat `AppIcon.appiconset` PNG. A flat PNG once had a transparent background and showed black in dark mode. If `actool` crashes on the icon with `attempt to insert nil object from objects[0]`, the toolchain is too old, as Xcode 26.5 was.

## This Mac

`ios-agent` queues builds and tests across repos. Its source is `scripts/ios-agent`, and the post-merge hook installs a change once it lands on `main`. On a new Mac, run `sudo install -m 755 ~/.local/lib/ios-agent/xcodebuild ~/.local/lib/ios-agent/xcrun /usr/local/bin/` and keep `/usr/local/bin` before `/usr/bin` in `PATH`. Absolute Xcode binaries and builds from the Xcode app bypass the queue.
