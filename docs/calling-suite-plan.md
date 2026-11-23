# Calling suite plan

The goal: when someone wants to call their partner, they pick Paeonia over FaceTime, WhatsApp and every other app. This file is the design and build order for the calling suite of November 2026. [The calling plan](calling-plan.md) keeps the decisions that are built. When a part of this plan is built, its decision moves there and this file says so.

Research ran on 2026-11-21: seven read-only agents searched Apple's documentation, the Apple Developer Forums, WWDC sessions through WWDC26 and the iOS 27.3 SDK's interfaces, and read how FaceTime, Signal, WhatsApp, Telegram and Discord do the same thing (Signal-iOS's source included). Each finding was checked against the code. Sources are linked where a decision rests on them.

## Ground rules

- Every way to start a call outside the app opens the app. No Apple source shows an App Intent starting a LiveCommunicationKit call from the background, a background intent that started a CallKit call failed with `requesttransaction` error 6 and Apple DTS pointed to handing the call to the app ([forum 766125](https://developer.apple.com/forums/thread/766125)), the microphone question cannot show in the background ([forum 769549](https://developer.apple.com/forums/thread/769549)), and the night question is an alert in the app (`CallStarter`).
- Every start goes through one path, `CallStarter.start`, so the night question, the rejoin, answering a call that rings and "already in a call" apply to all of them.
- Nobody's camera turns on without their own tap. A video call asks the caller for their camera. The partner answers with the camera off unless they tap "Answer with video".
- Calls are not called "private" or "end-to-end encrypted" anywhere. The media is DTLS-SRTP, and the keys travel through Paeonia's server.
- SharePlay is not used.

## What the research changed in the brief

- "In 10 min" sends both phones a time-sensitive alert with a Call action instead of ringing them (section 5).
- Flip moves to a button on the own preview, and a double-tap flips only the big own camera, because a double-tap on a preview would delay every swap (section 6).
- The deep link asks before it rings, because any app can open it (section 1).
- The partner answers a video call with their camera off, and "Answer with video" turns it on (section 1).
- Sleep mode keeps the screen on with a dim clock, so the clock, presence and a camera last the night, and the person locks the phone themselves if they want it dark (the developer's choice, 2026-11-22). It does not suggest Voice Isolation (section 4).
- Streaming apps probably show black in a shared screen, and Paeonia does not offer a way to watch them together (section 2).
- The Apple Watch and a CarPlay app are not built now, and the Mac is switched off for release (section 8).

## Bugs the research found

These are fixed first, because later parts build on them.

1. A call back from Recents or Siri skips the night question and ignores video. `PaeoniaApp.onContinueUserActivity` sends `INStartCallIntent` to `CallEngine.startCall(from:)`, which calls `startOutgoing` directly and never reaches `CallStarter`. The calling plan says a call back "goes through the same start path as the in-app buttons", which held only at the engine. Fixed on 2026-11-21 with the shared base in section 1.
2. The "Their time" Lock Screen widget shows the partner's time zone while they do not share their location. `readLockScreenState` sends `time_zone_id` always (`backend/convex/lib/lockScreenState.ts:175`), while `calls:get_call_context` hides it unless `isSharingUnpaused` (`calls.ts:261`). The calling plan's rule is that the zone tells roughly where they are.
3. Replying to a missed call from the notification fails with "reply not sent". The missed-call push uses the `message` category, which offers Reply and Heart, and `NotificationQuickActionHandler.reply` refuses every type but `thread_message_sent`.

Bugs 2 and 3 are fixed (e96ad6f4b and 0809bf2c0).

## 1. Start a call from outside the app

### Shared base

Built on 2026-11-21. The decision is in [the calling plan](calling-plan.md), under the call that starts from outside the app's screens: `CallStartRequest` and its holder in `PaeoniaShared`, taken by `CallOverlayHost` and run by `CallStarter`, with the 30 second deadline, the hard 60 seconds, the checks right before the call rings, and what cancels or drops a request. `continueCall` leaves a request, which fixed bug 1.

Left for the parts below:

- A link is not the person's tap (see "Deep link"), so it never starts, answers, rejoins or turns a camera on. It leaves no request.
- On a cold launch UIKit hands activities and shortcut items only to the scene's connection options ([forum 656997](https://developer.apple.com/forums/thread/656997)). The waiting request covers that, and the quick action's scene delegate leaves its request the same way.
- `CallStartRequest.Source` has `.paeonia` for the control and the widget buttons, `.quickAction` for the Home Screen quick action, and `.appShortcut` for the App Shortcut. The control leaves `.paeonia`.

### Video from the start

Built on 2026-11-21. The decisions are in [the calling plan](calling-plan.md): the phone button's long press, the caller's camera filling the screen while a video call rings out, the partner answering with the camera off, and the video rows in "Just us".

It differs from the first plan in three places:

- The ring pill keeps Decline and Answer. Only the full ringing screen has "Answer with video", because a third button crowds the pill on a 375 point phone.
- The long press on `CallButton` is a menu with a primary action, not a context menu, because the button sits in navigation bars.
- A caller who refuses the camera gets a voice call, not a failed call.

Still to check on the phones before any control or widget starts video calls: the partner's Lock Screen says "Paeonia Video", Recents marks video on both phones, a call back from a video entry starts video, and the partner's camera stays off after an answer from the Lock Screen.

### Deep link

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): `PaeoniaDeepLink.call(video:)`, `CallReadyScreen`, and `CallOverlayModel.openFromDeepLink(video:)`. Scenarios: `call-ready` and `call-ready-video`.

### Call control

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md), under the two controls. It differs from this plan in one place: `StartPartnerCallIntent` also sets `allowedExecutionTargets` to `.main`, so `perform()` runs in the app's process and the in-memory request reaches the app. The checks in "Phone checks" below have not run yet.

The plan was: `StartPartnerCallIntent` in `PaeoniaShared`, a member of the app and the widget extension, which Apple requires for a control that opens the app ([creating controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system)). `@Parameter video: Bool` and `supportedModes = .foreground(.immediate)` (`openAppWhenRun` and `ForegroundContinuableIntent` are deprecated since iOS 26). Its `perform()` only leaves a start request in the shared holder. The extension never links the call engine, and the foreground mode runs `perform()` in the app. Two `ControlWidgetButton`s, "Call" and "Video call", whose label reads the partner's short name from the App Group. The name already shows on a locked phone for an incoming call, so it may show on a control. `ControlCenter.shared.reloadAllControls()` runs where the Lock Screen widgets reload for a name change, and in the privacy purge.

### Widgets

- Lock Screen: `TheirTimeLockScreenWidget`'s rectangular family gets a phone button (`Button(intent:)`) at its trailing edge. The rest of the widget still opens Us. Accessory widgets draw images as a grey silhouette, so the Lock Screen shows no photo.
- Home Screen: a new small and medium "Robin" widget with the partner's face, their local time and a moon at night, and Call (small) or Call and Video (medium). Without a shown time zone it shows no time and no moon.
- Bug 2 is fixed first, with a `widget.test.ts` case.
- On a locked phone widget buttons do nothing until the person unlocks ([interactivity](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)). That is fine, because the call opens the app anyway.
- The one-button test widget is built: "Call button test" (`CallButtonTestWidget`), a small Home Screen widget in debug builds only, with one `Button(intent: StartPartnerCallIntent(video: false))`. Its phone test has not run.
- Developers report a widget `Button(intent:)` that did nothing while the same intent opened the app from Siri ([forum 777065](https://developer.apple.com/forums/thread/777065), [forum 762479](https://developer.apple.com/forums/thread/762479)), and a second tap target in a rectangular Lock Screen widget is unproven. So a one-button test widget runs on the phone before either widget is built. If the button fails, no widget calls with one tap from a tap target that covers the whole widget, because `Link` does not work in the small and accessory families and `widgetURL` covers the whole widget. The Lock Screen widget then keeps opening Us and gets no call button, the small widget opens "Call Robin?" through the deep link, and only the medium widget uses `Link` buttons with a random token that the app keeps in the App Group, so they skip "Call Robin?".
- The photo reuses the partner avatar that `PartnerAvatarSharingService` already writes to the App Group and the purge already deletes, downscaled if a widget needs a smaller copy.

### App Shortcut

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): `CallPartnerShortcutIntent`, `VideoCallPartnerShortcutIntent`, `CallPartnerEntity` in `Features/Siri/Calls/CallPartnerShortcutIntent.swift`, `PaeoniaChatShortcuts` (7 of 10 shortcuts, gated on iOS 27.3), and English and Norwegian Bokmal phrases in `AppShortcuts.xcstrings`. iOS 27's `.phone.startCall` schema stays out for now because reports show Siri never calling `perform()`.

### Quick action

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): `CallQuickActions` (`Services/Calls/CallQuickActions.swift`), `PaeoniaSceneDelegate`, `PaeoniaAppDelegate.application(_:configurationForConnecting:options:)`, and clearing in `LocalPrivacyPurgeService` and `RootView`. Verify on simulator and phone that `onOpenURL` and `onContinueUserActivity` still reach SwiftUI with `PaeoniaSceneDelegate` in place ([forum 760024](https://developer.apple.com/forums/thread/760024)).

### Phone checks

The control from Control Center, the Lock Screen and the Action button, cold, warm and locked, with App Lock on and off. The night question after unlock. The partner's Lock Screen saying "Paeonia Video", Recents marking video on both phones, and a call back from a video Recents entry starting video. The partner's camera staying off when they answer from the Lock Screen. Siri in English and Norwegian. The quick action gone after sign-out.

## 2. Reliability

### Declined on another device

Built on 2026-11-21. A missed call's chat row keeps why its ring stopped, `calls:get_ring_outcome` tells only the person called that they declined, and a ringing phone whose row goes away asks it before it ends as declined elsewhere or missed. The decision is in [the calling plan](calling-plan.md), under "Decisions" and the Decline row of "Call states".

### The partner's name on a locked phone

Built on 2026-11-21. The ring's push carries `caller_name`, and the app writes the name cache where it saves the access snapshot. The decision is in [the calling plan](calling-plan.md), under "Decisions" and the "Ringing" design note.

### Targets

- At least 99% of answered calls connect, and at least 99% have sound both ways within 2 seconds of the answer, with a median under 0.7 seconds, answers on the Lock Screen included.
- From Wi-Fi off to sound back: median 2 seconds, 95th percentile 5 seconds, no dropped call in 30 tries.
- A one-hour video call at room temperature never reaches `critical`, reaches `serious` no sooner than FaceTime, and drains at most 1.2 times FaceTime's battery.

Two phones can show 99% only over about 300 calls, so `scripts/devices` gets a soak loop that calls, answers and hangs up.

### What the quality report adds

- First sound: milliseconds from the answer to the system's audio activation, to the microphone recording, to the first sent audio packet, to the first received packet, and to the first played audio from the partner (`jitterBufferEmittedCount` above zero while the engine plays), and whether the answer was on a locked phone. These stay separate fields, because a packet is not sound, and DTX and mute send packets that hold none. Until the first sound the stats poll every 100 ms, since a 2 second sample cannot measure a 2 second target.
- Moving between networks: network changes, the longest reconnect, audio interruptions and their length, the share of concealed audio, path switches and the network types seen.
- Comfort: seconds in each thermal state, seconds until `serious`, battery at the start and end, seconds unplugged, Low Power Mode. iOS rounds battery level to 5% ([forum 732903](https://developer.apple.com/forums/thread/732903)), so the side by side with FaceTime uses Xcode's Power Profiler on the phone.
- The microphone mode the person chose and the one in use, and whether the camera's format supports Portrait, Center Stage, Studio Light and reactions.

`scripts/call-reports --summary` prints the percentiles and how many finished calls sent a report.

Built on 2026-11-21, with every field above. The quality report decision in the calling plan lists them.

### iOS's own effects

Paeonia declares the `voip` background mode, so Portrait, reactions and Center Stage are on by default and need no Info.plist key. The microphone modes need a voice-processing microphone, which the call has, and no app can choose one: "Mic mode is, by design, entirely under the user's control" ([forum 829792](https://developer.apple.com/forums/thread/829792)). Two things to check first:

- The camera may block the effects. LiveKit's capturer uses an `AVCaptureMultiCamSession` on phones that support it, which allows only formats that support several cameras at once. Its source in webrtc-sdk m150 (`RTCCameraVideoCapturer.m`) confirms it: `createCaptureSession` shares one multi-camera session wherever `AVCaptureMultiCamSession.isMultiCamSupported`, and `supportedFormatsForDevice` returns every format of the camera, so `CallCamera` picks its format without looking at multi-camera support. The camera's start logs the format's effect flags. If they are off, the capturer gets a plain `AVCaptureSession` (with `automaticallyConfiguresApplicationAudioSession = false`), since a call never runs two cameras.
- When the room is loud, the call offers Voice Isolation once, where its other notices show: "It's noisy around you. Voice Isolation helps Robin hear you." Turn on opens the system's picker (`AVCaptureDevice.showSystemUserInterface(.microphoneModes)`). Loud is a noise floor above about −45 dBFS, the quietest window of the last 30 seconds of the microphone's level from WebRTC's `totalAudioEnergy`, while the built-in microphone is on and Voice Isolation is not. The threshold is set on a phone with a fan and café noise.

### Streaming apps in a shared screen

No Apple source covers ScreenCaptureKit and protected video on iOS 27, and protected video has long shown black in recordings and mirroring with its sound still playing. Expect Netflix, Disney+, Max, Prime Video and the Apple TV app to show black, and YouTube and Photos to work. One test on the phones settles it. Paeonia does not offer a way to watch them together. A "Watch together" pill with a 3-2-1 countdown and a shared pause, while each partner plays the film in their own app, was dropped on 2026-11-23: Paeonia cannot see or control another app's player, so the two drift apart after a pause, an ad or buffering, and the couple can count down out loud on the call anyway. Watching together comes back only as video that Paeonia plays itself, which it can keep in step. Loading a streaming site in a web view with the person's login breaks the services' terms and risks App Review.

### Real-phone runs

Each case lists what to do, what proves it and what failure to look for. The proof comes from `scripts/devices logs <device> "<start>" CallAudio` or `CallStats`, and `scripts/call-reports --hosted`. The phones sit in different rooms, or one uses headphones.

- Ringing a locked phone, with the app in the background, swiped away, and after a restart before the first unlock, answered and declined on the Lock Screen, both ways. Proof: `connected N ms after the answer`, a `CallAudio` activation and `recording=true`. Failures: no activation and the call ending after 5 seconds, an old or missing name.
- AirPods connected before and during the call, answered and ended from the stem, put in the case, Speaker both ways, and a car. Proof: the Bluetooth route and `recording=true` after every change. Failures: one-way audio, `.defaultToSpeaker` taking the sound off the car.
- Wi-Fi off and on in a video call, walking out of Wi-Fi range, and 10 seconds of Airplane Mode. Proof: the reconnects line and sound and video back on both. Failure: a walk-out gives no path event until ICE disconnects, so measure that gap.
- A timer that goes off, Siri, another app's call declined, a phone call (which ends Paeonia's call), and Reset Media Services. Proof: the session going inactive and resuming, and the partner's received audio above 0 kbps.
- Ludo on the speaker at full volume, 30 seconds of dice alone, then both talking over it, on the speaker, the earpiece and AirPods, and under Wide Spectrum. Proof: the partner's ear, and the sender's audio bitrate staying at the silence floor while only dice play.
- The iPhone shares its screen and gets a Paeonia message, an iMessage, Control Center and a password field, with the Screen Sharing notification setting on and off, and FaceTime's own share for comparison. Failure: banner text the iPad can read.
- Netflix and YouTube in a shared screen.
- The side by side with FaceTime: same room and network, both unplugged above 80%, brightness fixed, 20 minutes to cool between runs, each phone facing a screen playing the same video. 60 minutes of each, with Power Profiler traces, swapping the order the next day. Setup time by a metronome beside the caller and 240 fps video of the answering phone, 10 tries each, locked and unlocked, Wi-Fi and 5G.

## 3. Missed and declined calls

Built on 2026-11-22. The decisions are in [the calling plan](calling-plan.md), under the no-answer screen, the call that lets go of its audio when it ends, declining with a message, and the notification after a decline in the system's call UI. The call states' Decline row has the server's part. Scenarios: `call-ended-no-answer`, `call-no-answer-reply`, `call-no-answer-recording`, and `call-incoming` for Message above Decline.

It differs from the first plan in these places:

- The ring pill's Decline gets no menu. Only the full ringing screen has Message, because the full screen is one tap away and the pill stays two buttons.
- The reply's message id is the outbox operation's id, and that is what makes a retry safe. The mutation writes no `client_operations` row, so the reply needs only `p_reply` and `p_client_operation_id`.
- `decline_call` returns the reply's message id and the chat's thread id, so the phone can replace the message it shows as sending.
- A voice message that is still unsent when the no-answer screen goes becomes the voice draft of "Just us", unless "Just us" already has one. Then it stays on the no-answer screen, like a video. A video stays in its camera, because the chat has no place for a recorded video draft.
- The no-answer screen shows the partner's first text message in "Just us" after the call's row. A decline reply has no mark of its own, and a message the partner types in the chat in those 60 seconds answers the call as well.
- The notification after a decline in the system's call UI shows only while Paeonia is not in front, because the app drops every notification that arrives while it is open.
- A decline's reply, the reply from the missed-call push and a voice or video message from the no-answer screen reply to the call's row, and "Just us" quotes the call above them as the reader sees it. Scenario `call-just-us-replies`.

Still to check on the phones: Voice message and Video right after an unanswered call, where the system must first deactivate the call's audio, the partner calling back during a recording, "Reply to Robin?" after a decline on the Lock Screen and from the banner, with the phone locked and unlocked, and with the Lock Screen detail setting on and off.

## 4. Sleep call mode

Built on 2026-11-22, except the automatic end, which is not built. The decisions are in [the calling plan](calling-plan.md): the moon in the top bar, `CallSleep` with the `sleep` and `rest` relay messages, `CallSleepScreen`, the camera in sleep mode at `CallVideoLimits.sleep`, the silent end and `end_call`'s `p_asleep`, the timer, and `CallQuiet` with the log lines for the overnight check. Scenarios: `call-sleep`, `call-sleep-timer`, `call-sleep-controls`, `call-sleep-toggle`, `call-sleep-turned-off`, `call-bubble-sleep`, `call-sleep-video`, `call-sleep-video-sideways`, `call-sleep-video-controls` and `call-sleep-video-paused`.

It differs from the first plan in these places:

- A camera stays on in sleep mode. The first plan turned both cameras off and left sleep mode when one turned on. The developer then said some people want the camera on while they sleep, so sleep mode leaves a running camera on, the sleep screen has Camera and shows the partner's video dimmed, and the camera sends 5 frames a second at up to 150 kbps from a small capture.
- Starting a screen share leaves sleep mode.
- The timer is picked from Timer on the sleep screen, after the moon turned sleep mode on with no timer.
- The partner's rest also becomes unknown when this phone's own relay socket drops, because nothing the partner's phone says arrives then.
- `p_asleep` marks every end nobody tapped for while sleep mode is on: the timer, a connection that did not come back and lost audio. The automatic end will use the same path. The server's own ends, the 12 hour limit and the sweep, write a plain row.
- The timer travels as the seconds left, and each phone sets its end on its own clock, so a phone with a wrong clock ends the call neither early nor late.
- The phones work out and send their rest already, with a first guess of −50 dBFS for loud, so the overnight logs show whether the measurement works. Nothing acts on it.
- Nothing in the app can make an alarm sound or sound louder during a call. The code logs the interruption and whether the microphone records again 2 seconds after the audio may resume, and the alarm check below decides the timer's default.

### Ending by itself

Not built. It comes last in sleep mode, after overnight logs from the phones show that the measurement works. A false end drops a call the couple wanted all night, with no sound by design.

A phone rests when it is plugged in (`CallDevicePower`) and its level has shown no sound for 30 minutes (`CallQuiet`, built, in the calling plan). When both phones rest and each has heard the other's fresh `rest`, the caller's phone ends the call through the normal end path with `asleep` (`CallServerEnd.endAsleep`). `end_call` runs one at a time on the server, so a second end is harmless. A phone that is unplugged, hears sound, is unknown or loses the relay keeps the call. Snoring counts as sound, so a snorer's call lasts until the timer or the morning. The threshold is set from the overnight logs. What is left to build is that one rule in the engine, with its test window, and the threshold.

### Still open in audio and power

Three power trims are candidates: capping the audio sender at 16 kbps (`maxBitrateBps`, no new offer), sampling stats every 10 seconds instead of 2, and stopping WebRTC's info-level logger. They are built only if the power runs below show a gain. The rest measurement reads the 2-second samples, so a slower sample changes `CallQuiet` too. Ptime and FEC stay, since changing them needs a new offer and an ICE restart. The 15 second heartbeat and the relay's ping stay, because the server's sweep needs them.

### Phone checks

None of these has run. Read the logs with `scripts/devices logs <device> "<start>" CallStats` and `CallAudio`.

- Screen: with sleep mode on and Auto-Lock at 30 seconds, the screen stays on all night. Locked with the side button, the call goes on, and the sleep screen is there after unlock. The partner's phone says "Robin turned on sleep mode".
- Silence: every end in sleep mode is silent on both phones and in the system call UI: End on either phone, the timer, Airplane Mode on one phone until the call gives up, and the partner's app swiped away. A heart makes no sound and no taps on a locked and an unlocked phone. "Just us" says "ended while you slept" after the timer and the drop, and not after End.
- Timer: 30 minutes set on one phone shows the same "Ends at" on both, and ends the call on two locked phones.
- Power: three 2-hour runs, unplugged on Wi-Fi: locked, the sleep screen with Auto-Lock off, and locked with a fan running. Battery per hour from the "sleep mode" and "sleep minute" lines, audio kbps and packets a second from the 10 second stats line. Silence should be about 2.5 packets a second.
- Threshold: the "sleep minute" levels for a silent room, a fan, a white noise machine, breathing at 30 cm, played snoring, speech at 1 m and the phone under a pillow.
- Breathing by ear at 30 cm and 1 m, in Standard and Voice Isolation, with the fan on and off.
- An alarm in the morning, locked on the speaker and with AirPods: its volume, whether the partner hears it, and the microphone recording again within 2 seconds after (`recording=true` in `CallAudio`'s "2 s after resumption" line, if iOS reports an interruption at all). People report alarms playing too quietly during FaceTime calls ([Apple Community](https://discussions.apple.com/thread/252140353)). A quiet alarm makes a timer the default instead of off, and the sleep screen then says so.
- A full night plugged in, direct and through TURN: the "sleep: this phone is resting" lines and when they came, every "quiet time starts over" line and its reason, reconnects, the hottest thermal state, and whether iOS ended the app.
- A night with the cameras on, both phones plugged in with Auto-Lock set to Never, one run direct and one through TURN. From the logs: the "camera limit" line when sleep mode turns on (150 kbps, 5 fps, small capture) and again when it turns off, the size and frames a second each phone sends in the stats line and the "sleep minute" line (about 640x360 at 5), the heat and battery each minute, and the hottest thermal state. A phone that reaches `serious` with the camera at the sleep limit means the limit is too high or the camera should turn off by itself. By eye: the partner's dimmed video against a dark room, whether the clock stays readable over a bright picture, and whether 5 frames a second in the dark shows a face at all.
- The same with Auto-Lock at 30 seconds: each phone's camera pauses when it locks, the partner's sleep screen goes black and says "Robin's camera is paused", and the video comes back after an unlock. This decides whether sleep mode should keep the screen awake while this phone's own camera is on.
- The camera across sleep mode: a video call where one partner taps the moon keeps both cameras on at the sleep limit, Wake up brings back 1080p at 30, and Camera on the sleep screen turns this phone's camera on and off without leaving sleep mode.
- StandBy on a charging iPhone on its side during the call.
- The automatic end, once built, with a 3-minute test window: silent on both phones and in the system call UI, and kept by an unplugged phone, a noisy phone or a dropped relay.

## 5. Knowing when to call

### "Want to talk?"

Built on 2026-11-22 (see the calling plan) except the one-off plan and the busy rule, which come with planned calls and free or busy below.

An ask is a row in "Just us" (`thread_messages.talk`: asked, answered or expired, with the answer and a time). `ask_to_talk` writes it and sends an alert with Now, In 10 min and Tonight. An unanswered ask counts toward the badge. A mutation scheduled at the ask expires it after 2 hours, since a query cannot read the clock.

- Now opens the app and starts a call through `CallStarter`.
- In 10 min and Tonight make a one-off planned call (below) whose reminder comes at the time itself. Tonight asks the answerer to pick a time on their own clock, and suggests one only from their own evening, so nothing reveals the asker's or the answerer's hidden night.
- When the time comes, both phones get a time-sensitive alert, "Time to call Robin", with Paeonia's ring sound and a Call action. Whoever taps first calls, and that rings the other phone. The brief asked for both phones to ring. A VoIP ring is only for a call that a person's phone starts ([PKPushType.voip](https://developer.apple.com/documentation/pushkit/pkpushtype/voip), [forum 817976](https://developer.apple.com/forums/thread/817976)), every VoIP push must report a call, and a call the server starts has no caller's phone to send the media.
- Time-sensitive alerts need the `com.apple.developer.usernotifications.time-sensitive` entitlement and an `interruption-level` branch in `buildAppApsPayload`. An ask goes out passive during the person's own quiet night and while that person has set themselves busy. A planned call's reminder at a time the couple picked stays loud at night, as `question_time_reminder` does in `LOUD_AT_NIGHT_KINDS`, and goes passive only while the person is busy. "Tonight" is a `.foreground` action, because picking a time needs the app. A call that connects answers any open ask, and the expiry job updates the badge (`queueBadgeUpdate`).

### One rule for the partner's time zone

Built on 2026-11-22: the partner's status sheet on Us (`memberStatus:get_partner_status`) was the last place that showed a hidden zone.

The partner's time zone is shown only where `get_call_context` would show it, while they share their location. Without it, every part of this suite (the widget, the night question, a planned call, "Tonight", the next good time) shows only the person's own clock, applies only their own night, and shows no moon and no partner time.

### Free to talk or busy

Built on 2026-11-22 (see the calling plan).

`profiles.talk_status` (free or busy, until, set by hand or by Focus). By hand it lasts an hour, until 07:00, or until turned off. A dot on the partner's avatar shows it. While the partner is busy, Call asks "Robin is busy until 15:00. Call anyway?" with "Ask to talk instead". A Focus filter (`SetFocusFilterIntent`, "Show me as busy") sets it from a Focus. It needs no permission and says only what the person picked, and its parameter is optional so `perform()` runs with nil when the Focus ends ([forum 766761](https://developer.apple.com/forums/thread/766761)). `INFocusStatusCenter` is left out: it is one Bool, needs a permission prompt, and goes stale in the background. The Focus filter's `perform()` runs in the background with little time and may have no connection. It saves the change with a time and the signed-in account in the App Group first, then sends it, and the app sends any unsent change of the same account the next time it runs, so a Focus that ended never leaves the person busy on the server.

### The next good time

Built on 2026-11-22 (see the calling plan). "Ask to talk then" sends an ask whose alert waits until that time.

`CallNightCheck.nextSharedDaytime(after:mine:partner:)`, with the same 22:00 to 07:00 night, computed per time zone so daylight saving is right, with unit tests. The night question adds "Consider calling Robin in the morning instead (15:00 for you)" and "Ask to talk then". With no shared daytime, it picks the edge of the person's own day that cuts least into the partner's night. While the partner's zone is hidden, it says nothing.

## 6. Inside the call

### Together

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): `CallControls`, `callTogetherSheet`, the `together` relay message (`CallTogether`), `CallTogetherSharing` and `PaeoniaDeepLink.gamesHub`. It differs from this plan in three places. A topic or a memory tells the partner whenever the person opens one during the call, not only after Together, the way presence says any game. The callout reads "Opened today's question", like the callout for a game the partner opened, without the name. A memory opens on the same memory but not on the same photo, because the memory screen does not report which photo is open. Scenarios: `call-together-sheet`, `call-together-sheet-video`, `call-together-question` and `call-bubble-together-memory`.

The bottom row becomes Mute, Speaker, Camera, Together, End in every call. Flip moves onto the person's own preview as a small button, where FaceTime has it. A `.medium` sheet offers today's question, a topic, drawing together, a game (a new `.gamesHub` link that opens the Games tab), and a memory. Each row closes the sheet and then shrinks the call to its bubble through `CallOverlayModel.openCallout`. The call's window has no app environment, so a topic or a memory opens the Topics or Memories screen in the app, and the `together` message goes when the person opens one there during the call. Games and drawing already tell the partner through presence. The question, a topic and a memory send a `together` relay message, and the partner sees "Robin opened today's question" with the usual tap to open. A memory opens the same memory and photo on both phones. Following each other's swipes is left out, because screen sharing already shows what one person sees.

### Heart tap

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): the `heart` relay message, `CallHeartRate`, `CallHeartPulse`, `CallHaptics.heart` and `GameSound.heartbeat`. The "Send a heart" row is in Together. Scenarios: `call-heart-voice` and `call-heart-video` hold the heart still for a screenshot, and `call-hearts-voice` and `call-hearts-video` send one from Robin every 3 seconds for a recording.

A double-tap (`SpatialTapGesture`, for the 40 point rule) on the partner's face in a voice call, or on their video in a video call, but not while the partner's screen is shared, where the first tap resizes the stage, and a "Send a heart" row in the Together sheet for VoiceOver and Switch Control. The first tap on a video still shows or hides the controls at once, and a second tap inside 0.3 seconds and 40 points sends the heart and puts the controls back, so single taps never wait. A `heart` relay message, at most 3 a second. The partner's phone plays two soft taps with Core Haptics and a heart that pulses once over the face or video and in the bubble, and VoiceOver announces it. Haptics cannot play in the background ([forum 676629](https://developer.apple.com/forums/thread/676629)), so with Paeonia in the background or the phone locked, a quiet heartbeat sound plays in the call's own audio engine, where game sounds play. Call hearts do not count toward the Us tab's hearts.

### Flip and zoom

Built on 2026-11-22. The decision is in [the calling plan](calling-plan.md): `CallFlipButton` on the own preview, `CallDoubleTap`, and the pinch in `CallStageView`. Scenarios: `call-active-video` shows the flip button, and `call-video-back-camera` takes a pinch.

The flip button on the own preview. A double-tap on the own camera flips only while it is the big video, with the same first-tap rule, because a double-tap on a preview would delay every swap. A pinch on the own camera, while the back camera has a zoom range, calls `setBackCameraZoom(start × scale)`, and the slider follows because it reads the same value. The pinch has priority on that view, and the swipe down that shrinks the call ignores two fingers. SwiftUI's `DragGesture` cannot see the second finger, so the pinch's state turns the drag off while it runs.

## 7. What a call leaves behind

### The call card (built)

Moved to [calling-plan.md](calling-plan.md). `endCall` records games played and the daily question answered on the call row, `memory_media` stores `call_id` (including through `attach_memory_media`'s `p_call_id`), `get_thread_messages` projects up to 3 photo thumbnails plus memory, games and question onto completed call rows without adding reads to the thread list, and `ThreadChatCallRow` renders the card only when it has one of those.

### Streak and recap (built)

Moved to [calling-plan.md](calling-plan.md). `calls:record_call_streak_day` is scheduled from `answer()` at one minute and again a minute into the next couple day, writing `call_completed` for both partners with per-call, per-day, per-person dedupe outside `endCall`, and anniversary recaps count completed calls and talking seconds (shown from an hour as "41 hours talking").

### Planned calls

Built on 2026-11-22 (see the calling plan).

Countdowns are date-only and remind at 09:00, so planned calls get their own table, `call_plans` (title, local time, the creator's time zone, a weekday or a date, weekly or once, skipped dates, the next time). Public functions save, skip one, delete and list, each tested against someone outside the couple. Each plan has a revision that every save raises. An internal function scheduled for the reminder sends each partner one time-sensitive reminder with a Call action, then schedules the next. A weekly plan reminds 10 minutes before, and a one-off plan from an ask at the time itself. The job carries the plan's revision and the occurrence, and does nothing when either changed, when the couple is no longer active or has no access, or when the occurrence was skipped. Its dedupe key is the plan and the occurrence, and the push queue checks that the plan still has the occurrence before it sends. A local time that does not exist on a clock change day moves to the next minute that does, and a time that happens twice uses the first. The Us tab shows "Sunday call · in 2 days · 20:00", with "(14:00 for Robin)" only while the partner's time zone is shown. A call near the time marks it "Talked · 42 min". A missed plan sends nothing more, changes no streak and moves to next week.

## 8. Apple Watch, CarPlay and the Mac

- Apple Watch: not now. iOS does not pass a third-party call from the iPhone to the Watch, and Apple DTS said in June 2026 that watchOS has never supported it ([forum 834779](https://developer.apple.com/forums/thread/834779)). A Watch app would have to be its own client with its own sign-in, VoIP token and WebRTC, and LiveKit's WebRTC has no watchOS build. WhatsApp's Watch app shows calls and cannot answer them.
- CarPlay: test before building. CallKit calls show in CarPlay's call screen without a CarPlay app, and LiveCommunicationKit's behavior there is unverified. The test needs a car or Apple's CarPlay Simulator with a phone. A CarPlay app icon needs the `carplay-communication` entitlement, which Apple must grant, and its guide still asks for CallKit and `INStartCallIntent`.
- Mac: calls cannot ring in an iPhone app on a Mac ([forum 685428](https://developer.apple.com/forums/thread/685428)), and a Mac with a VoIP token would take every ring and fail. Mac and Vision Pro availability goes off in App Store Connect before release, an item on the release checklist since the plan's review.

## Build order

Each step lands as small signed commits on `feat/partner-calling-suite`, proven on the simulator or the phones before the next.

Every later step's phone test reads the new report fields, so they come first, and each step after that ends with its own check on the phones.

1. The three bugs. The declined-elsewhere and stale name fixes (built). The quality report's new fields and the camera's effect flags (section 2, built).
2. A baseline on both phones: the real-phone runs in section 2, the alarm test from section 4, and Netflix in a shared screen.
3. The shared start base and video from the start (section 1). It ends with a check on the phones of what answering a video call from the Lock Screen does, before any control or widget starts video calls.
4. Deep link, quick action, control and App Shortcut. The widget button test, then the widgets.
5. Missed and declined calls (section 3, built).
6. Inside the call: Together, flip, zoom, heart (section 6).
7. Sleep call mode without the automatic end (built), then overnight logs, then the automatic end, which is not built (section 4).
8. The call card, streak and recap (section 7, built).
9. "Want to talk?" with one-off plans, then weekly plans, the next good time, free or busy by hand, and the Focus filter (sections 5 and 7).
10. The Voice Isolation notice once its threshold is set, the long side by side with FaceTime, the soak loop and the CarPlay test.
