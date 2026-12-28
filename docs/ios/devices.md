# Testing on the developer's iPhone and iPad

`scripts/devices --help` lists the commands. This guide says when to use the devices and what to leave alone.

The iPhone is Cold Harbor, the iPad is Allentown and the DevPhone 18 Pro is `devphone`. The app is in Norwegian. The tabs are "Oss" (Us), "Chatter" (Chats), "Kamera" (the camera), "Spill" (Games) and "Minner" (Memories). "Deg" (You) is a button under the picture on Oss.

Use a device for anything it shows better than a simulator: the real app with real data, iPad hardware, performance and smoothness, the camera, haptics, sound, widgets, pushes, background work, calls, screen sharing and Picture in Picture. The developer prefers a device for these (2026-11-17). If your change needs a device that `scripts/devices status` does not show, ask the developer to connect it and say what you will test. Calls need two devices. Keep developer scenarios and UI tests on the simulator, because they need fixture data.

## Rules

On the iPhone and iPad:

- They are the developer's own devices. What you do on them is real. A call rings out loud and lands in Recents, and a message reaches the partner.
- Keep the app's data. Never uninstall the app, sign out, leave the couple or delete content you did not create. Content you create for a test is fine, and you remove it afterwards when the app lets you.
- Install only builds that talk to `api.paeonia.no`. When the developer agrees to a local-backend build for a task, reinstall a production build and sign the partner back in when you are done.
- Change a device setting only when the test needs it, and set it back afterwards.

The DevPhone is a test phone, used like a simulator. Install any build, including a local-backend one, and uninstall, reset, sign in and out and change settings as the test needs. It has no passcode, so a sleeping DevPhone wakes for `snapshot` or `home`, though not for `open`. Keep it without one.

On all three:

- Run `scripts/devices release` when you are done.
- `agent-device` cannot wake a locked screen, so a command on a locked device stops at once. Ask the developer to unlock it.
- System UI, such as a system sheet, an alert or the call banner, is in no snapshot. Tap it by coordinates from a screenshot.
- Save screenshots in `~/agent-shots/paeonia/<date>-<topic>/`, not `/tmp`. T3 loads each image you read from its path, so one under `/tmp` turns into "Image unavailable" once it is deleted, and Claude's Read hook refuses images under `/tmp`.

## A call between the two

1. `scripts/devices install`, then `scripts/devices iphone open no.paeonia.app` and the same for the iPad.
2. `scripts/devices iphone press 'label="Ring Leif"'` opens a menu. Press `'id=calls.start.voice'` ("Lydsamtale") in it, then `scripts/devices ipad wait text "Svar" 15000`.
3. Screenshot the ringing device, answer with `press 'label="Svar"'` ("Avvis" declines), and check `scripts/devices ipad appstate`. `runningForeground` means Paeonia stayed in front.
4. Hang up with `press 'label="Legg på"'`. The other buttons are "Demp" (mute), "Høyttaler" (speaker), "Kamera" and "Del skjermen din" (share your screen).
5. Read both devices' call reports with `scripts/call-reports --hosted 2`.

To share a screen with motion on it, press "Del skjermen din", screenshot, and tap "Del hele skjermen" in the system sheet by coordinates (about 220, 554 on the iPhone). Then play a video in another app, such as `scripts/devices iphone open com.google.ios.youtube "https://www.youtube.com/watch?v=aqz-KE-bpKQ"`. Open Paeonia again before you tap in it, and leave nothing playing when you finish.

## Measuring smoothness

Measure speed, heat and battery on `scripts/devices install --release-build` (fast incremental `-Osize` build; add `--full-release-build` when you specifically need whole-module + ThinLTO matching App Store archives).

For heat in a video call, ask the developer to place the call by hand: the call screen keeps its controls up in a Paeonia that `agent-device` drove, and restarting Paeonia ends the call. Cold Harbor's Time Profiler also stops after about a second ("Device got disconnected") while an `agent-device` runner runs there. `xcrun devicectl device capture screenshot --device <udid> --destination <png>` checks the screen without a runner. Record both phones at once with `xcrun xctrace record --template 'Time Profiler' --instrument 'Activity Monitor' --instrument 'Thermal State' --instrument 'Core Animation FPS' --all-processes --time-limit 30s --device <udid> --output <scratch>/<name>.trace`.

An `agent-device` recording on a device runs at 7.5 frames a second, too slow to show a hitch, so use Instruments. Find the app's process id with `xcrun devicectl device info processes --device <udid> | grep PaeoniaApp$`. Start `xcrun xctrace record --template 'Animation Hitches' --device <udid> --attach <pid> --time-limit 15s --output <scratch>/hitches.trace` in the background and drive the animation while it records. The trace finishes writing some time after the limit, so export it only once the command has ended: `xcrun xctrace export --input <trace> --xpath '/trace-toc/run[@number="1"]/data/table[@schema="hitches"]'`. No rows means no hitches. The `displayed-surfaces-per-second` table shows the animation drew, at about 55 to 60 a second. A trace is about 1 GB, so delete it afterwards.

## Logs and widgets

- A device keeps only lines logged at the default level or above, so `.info` and `.debug` lines never reach `scripts/devices logs`. Collecting needs a USB cable.
- Search the archive with `/usr/bin/log show <archive> --predicate '...'`. zsh has its own `log` command, so write the full path.
- For calls, the system's call services log as `callservicesd` and `InCallService`. `shouldPresentDismissedForCall` there says why the system showed a banner, its full-screen call UI or nothing.
- Widget pushes reload widgets only with Settings > Developer > WidgetKit Developer Mode on. Ask the developer to turn it on before you blame code. `xcrun devicectl device copy from --domain-type appGroupDataContainer --domain-identifier group.no.paeonia.app` reads `Library/Preferences/group.no.paeonia.app.plist`.

## The DevPhone is stuck offline

`agent-device` works through a small control app on the phone. When iOS wants to check that app with Apple and the phone is offline, it shows "Kan ikke verifisere app" and the app doesn't open. Then nothing can tap airplane mode off. This happened on 28 December 2026, when a recording was started while the DevPhone was offline.

Run `scripts/devphone-online`. Airplane mode turns off the radios but not the cable, so the script shares the Mac's internet over the cable, turns airplane mode off and Wi-Fi on with the control app, and undoes the sharing. It takes about 15 seconds. The comment at the top of the script says how. The cable must be in, and other agents lose nothing but the phone's connection to the Mac for a few seconds. Paeonia is not restarted, so an unsent picture stays.

- Restarting the phone doesn't help, because airplane mode stays on. `devicectl` has no switch for it, and Apple's Internet Sharing doesn't answer the phone on that cable.
- To avoid it, open the control app and check that it answers before you turn on airplane mode, and never start a recording while the phone is offline.

## First-time setup

These are done on this Mac and need doing again only on a new Mac or after a reset:

- `sudo DevToolsSecurity -enable`, so `agent-device` can drive a device without a prompt for each command.
- Developer Mode on each device, and each device trusted by this Mac.
- `agent-device` from T3's tools (`~/.t3/tools/agent-device`). Its runner app (`no.hkarlsen.agentdevice.runner`) is signed with team 48ZSLD4RMP and installs itself on a device at the first `open`.
