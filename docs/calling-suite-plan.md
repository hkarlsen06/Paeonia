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
- Sleep mode lets the phone lock, and does not suggest Voice Isolation (section 4).
- Streaming apps probably show black in a shared screen. A synced countdown is the way to watch together, after launch (section 2).
- The Apple Watch and a CarPlay app are not built now, and the Mac is switched off for release (section 8).

## Bugs the research found

These are fixed first, because later parts build on them.

1. A call back from Recents or Siri skips the night question and ignores video. `PaeoniaApp.onContinueUserActivity` sends `INStartCallIntent` to `CallEngine.startCall(from:)`, which calls `startOutgoing` directly and never reaches `CallStarter`. The calling plan says a call back "goes through the same start path as the in-app buttons", which held only at the engine.
2. The "Their time" Lock Screen widget shows the partner's time zone while they do not share their location. `readLockScreenState` sends `time_zone_id` always (`backend/convex/lib/lockScreenState.ts:175`), while `calls:get_call_context` hides it unless `isSharingNow` (`calls.ts:261`). The calling plan's rule is that the zone tells roughly where they are.
3. Replying to a missed call from the notification fails with "reply not sent". The missed-call push uses the `message` category, which offers Reply and Heart, and `NotificationQuickActionHandler.reply` refuses every type but `thread_message_sent`.

Bugs 2 and 3 are fixed (e96ad6f4b and 0809bf2c0).

## 1. Start a call from outside the app

### Shared base

A start request (`CallStartRequest`: an id, `video`, the source, an optional requested handle and a deadline) waits in a small holder in `PaeoniaShared`, so the widget extension can compile the intents that leave one. `CallCenter` and the call engine stay in the app. An intent, a quick action or a Recents call back can leave a request before any screen exists. `CallOverlayHost`, which owns `CallStarter`, takes the request with `.onChange(initial: true)`, closes covers the way `PresencePillLayer` does, and runs `CallStarter.start(partnerName:video:)`.

The request carries its id and deadline through the microphone and camera questions, the time zone lookup and the night question. Right before the call starts, the app checks again that it is in front, unlocked, in the same couple, that a requested handle is the partner's current name, and that the deadline has not passed. Going to the background, signing out and a change of couple cancel a request and any question it shows. The deadline is 30 seconds from when the app is open, unlocked and paired, so a cold launch or App Lock's cover does not use it up. A request that meets sign-in, pairing or the paywall is dropped. A call never rings later by surprise.

The source decides what a request may do. Paeonia's own control, widget button, quick action, App Shortcut and Recents are the person's tap in Paeonia, so their request may answer the partner's ringing call, rejoin a call, or move a call, as the in-app phone buttons do. A video request turns the person's own camera on in each of those cases, because they tapped Video. A link is not the person's tap (below), so it never starts, answers, rejoins or turns a camera on.

`continueCall` turns `INStartCallIntent` into a request, video when `callCapability == .videoCall`, which fixes bug 1.

On a cold launch UIKit hands activities and shortcut items only to the scene's connection options ([forum 656997](https://developer.apple.com/forums/thread/656997)). The waiting request covers that.

### Video from the start

Today `StartConversationAction(..., isVideo: false)` is fixed and the partner reports `capabilities: []`, so the partner sees "Paeonia Audio".

- Backend: `start_call` takes `p_video`, stored as `calls.is_video`, returned by `get_live_call` and `prepare_call_ring`, and carried in the VoIP payload as `video`. Missed and finished call rows say "Video call" or "Missed video call".
- Caller: `startOutgoing(requestedHandle:video:)` asks for the camera next to the microphone, sets `session.isCameraOn` before the media starts, and passes `isVideo`. Media starts while it rings, and a ringing partner sends nothing before their answer (calling plan, line 49), so the caller's camera shows only in their own preview. While a video call rings out, the caller's own camera fills the screen, as FaceTime does. That changes the rule that the own camera fills the screen only while another video can swap back.
- Partner: `reportIncoming` passes `[.video]`, so the system says "Paeonia Video". `reportCapabilities` keeps `.video` for the whole of a call that started as video, so a moment with both cameras off does not turn it into "Paeonia Audio". `JoinConversationAction` has no video flag, so the system's Answer and the pill's Answer keep the camera off. The ring pill and the full ringing screen add "Answer with video".
- A long press on `CallButton` shows "Voice call" and "Video call". A tap stays voice, so game toolbars keep one button.

### Deep link

`PaeoniaDeepLink.call(video:)` parses `paeonia://call` and `paeonia://call?video=1`. Any app can open a custom URL scheme, so a link is never the person's tap. With no call, it opens the full call screen ready to call ("Call Robin?" with Call and, for video, the camera still off), and the tap there starts it through `CallStarter`. While a call rings, runs or waits to be rejoined, it only shows the full call screen. Paeonia's own widgets, controls and quick actions use the intent or the request, not the link.

### Call control

`StartPartnerCallIntent` in `PaeoniaShared`, a member of the app and the widget extension, which Apple requires for a control that opens the app ([creating controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system)). `@Parameter video: Bool` and `supportedModes = .foreground(.immediate)` (`openAppWhenRun` and `ForegroundContinuableIntent` are deprecated since iOS 26). Its `perform()` only leaves a start request in the shared holder. The extension never links the call engine, and the foreground mode runs `perform()` in the app. Two `ControlWidgetButton`s, "Call" and "Video call", whose label reads the partner's short name from the App Group. The name already shows on a locked phone for an incoming call, so it may show on a control. `ControlCenter.shared.reloadAllControls()` runs where the Lock Screen widgets reload for a name change, and in the privacy purge.

### Widgets

- Lock Screen: `TheirTimeLockScreenWidget`'s rectangular family gets a phone button (`Button(intent:)`) at its trailing edge. The rest of the widget still opens Us. Accessory widgets draw images as a grey silhouette, so the Lock Screen shows no photo.
- Home Screen: a new small and medium "Robin" widget with the partner's face, their local time and a moon at night, and Call (small) or Call and Video (medium). Without a shown time zone it shows no time and no moon.
- Bug 2 is fixed first, with a `widget.test.ts` case.
- On a locked phone widget buttons do nothing until the person unlocks ([interactivity](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)). That is fine, because the call opens the app anyway.
- Developers report a widget `Button(intent:)` that did nothing while the same intent opened the app from Siri ([forum 777065](https://developer.apple.com/forums/thread/777065), [forum 762479](https://developer.apple.com/forums/thread/762479)), and a second tap target in a rectangular Lock Screen widget is unproven. So a one-button test widget runs on the phone before either widget is built. If the button fails, no widget calls with one tap from a tap target that covers the whole widget, because `Link` does not work in the small and accessory families and `widgetURL` covers the whole widget. The Lock Screen widget then keeps opening Us and gets no call button, the small widget opens "Call Robin?" through the deep link, and only the medium widget uses `Link` buttons with a random token that the app keeps in the App Group, so they skip "Call Robin?".
- The photo reuses the partner avatar that `PartnerAvatarSharingService` already writes to the App Group and the purge already deletes, downscaled if a widget needs a smaller copy.

### App Shortcut

A separate app-only `CallPartnerShortcutIntent` in `Features/Siri/` joins `PaeoniaChatShortcuts`, so the control's `StartPartnerCallIntent` in `PaeoniaShared` keeps only its `video` parameter and the widget extension never compiles the app's Siri context (one provider per app, 10 shortcuts at most, 5 used). Phrases: "Call my partner on Paeonia", "Video call my partner on Paeonia", and "Call \(partner) on Paeonia" with a partner-only `AppEntity`, so Siri learns the nickname through `updateAppShortcutParameters()`, which runs again when the name changes. Every phrase keeps the app's name, because "Call Robin" alone goes to the Phone app. The provider is gated on iOS 27.3, and the call shortcuts stay inside that gate. The partner entity holds only the name Siri needs and answers under App Lock as the existing people query does. iOS 27's `.phone.startCall` schema is left for later: the one report of it has Siri never calling `perform()`.

### Quick action

One dynamic `UIApplicationShortcutItem` "Call Robin" and one "Video call", set when the partner or their name changes and cleared in the privacy purge, on unpairing, on losing access and while App Lock is on. A SwiftUI app gets quick actions only through a scene delegate, so `PaeoniaAppDelegate` returns a `UISceneConfiguration` with a small `PaeoniaSceneDelegate` that reads `connectionOptions.shortcutItem` on a cold launch and `windowScene(_:performActionFor:)` later. The UI tests that cover `onOpenURL` and `onContinueUserActivity` run after this change, because a scene delegate can change how those arrive ([forum 760024](https://developer.apple.com/forums/thread/760024)).

### Phone checks

The control from Control Center, the Lock Screen and the Action button, cold, warm and locked, with App Lock on and off. The night question after unlock. The partner's Lock Screen saying "Paeonia Video", Recents marking video on both phones, and a call back from a video Recents entry starting video. The partner's camera staying off when they answer from the Lock Screen. Siri in English and Norwegian. The quick action gone after sign-out.

## 2. Reliability

### Declined on another device

`endCall` deletes the call row for every reason, a ringing phone takes a row that went away as missed, and LiveCommunicationKit gets `.unanswered`, so the iPhone shows a missed call after the iPad declined. `callRecord` gains `end` (declined, canceled, timed out, left), written by `endCall`. A new query, `calls:get_ring_outcome`, reads the chat row by the call id and tells only the person called whether they declined it on another device. It refuses anyone outside the couple. The caller's side never reads `end`, so the caller still cannot tell a decline from a ring that ran out. The call row's sender is the caller, so `callOfMessage` takes the viewer and leaves `end` out for the caller, and "Download my data" leaves it out of the caller's export. On the phone, a ringing call whose row goes away asks for the outcome with a 1 second limit and ends as `.declinedElsewhere` (LiveCommunicationKit's `declinedElsewhere`) or `.missed`, and as missed when the server cannot answer. A call declined elsewhere shows no "Missed call", adds nothing to the unread count and sends no quality report. The row the decliner sees reads "Declined call" and stays off their badge.

### The partner's name on a locked phone

Only `CallPartner.current()` writes the ring name cache, and saving a nickname never touches it. `prepare_call_ring` adds `caller_name` from `nameForViewer`, the VoIP payload carries it, and the phone shows and caches it. The nickname is the recipient's own text, and alert pushes already carry it, so the design note that says the payload holds nothing a person wrote changes with it. The app also writes the cache where it saves the partner's name (`SwiftDataAccessSyncSnapshotRepository.save`).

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

### iOS's own effects

Paeonia declares the `voip` background mode, so Portrait, reactions and Center Stage are on by default and need no Info.plist key. The microphone modes need a voice-processing microphone, which the call has, and no app can choose one: "Mic mode is, by design, entirely under the user's control" ([forum 829792](https://developer.apple.com/forums/thread/829792)). Two things to check first:

- The camera may block the effects. LiveKit's capturer uses an `AVCaptureMultiCamSession` on phones that support it, which allows only formats that support several cameras at once. The camera's start logs the format's effect flags. If they are off, the capturer gets a plain `AVCaptureSession` (with `automaticallyConfiguresApplicationAudioSession = false`), since a call never runs two cameras.
- When the room is loud, the call offers Voice Isolation once, where its other notices show: "It's noisy around you. Voice Isolation helps Robin hear you." Turn on opens the system's picker (`AVCaptureDevice.showSystemUserInterface(.microphoneModes)`). Loud is a noise floor above about −45 dBFS, the quietest window of the last 30 seconds of the microphone's level from WebRTC's `totalAudioEnergy`, while the built-in microphone is on and Voice Isolation is not. The threshold is set on a phone with a fan and café noise.

### Streaming apps in a shared screen

No Apple source covers ScreenCaptureKit and protected video on iOS 27, and protected video has long shown black in recordings and mirroring with its sound still playing. Expect Netflix, Disney+, Max, Prime Video and the Apple TV app to show black, and YouTube and Photos to work. One test on the phones settles it. The way to watch together without SharePlay is for each partner to play the film in their own app while the call keeps time: a "Watch together" pill with a 3-2-1 countdown, a shared pause and the time since start, over the relay. That is for after launch. Loading a streaming site in a web view with the person's login breaks the services' terms and risks App Review.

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

### Call again, a voice note or a video

`CallScreen.endedActions` shows nothing for `.noAnswer`, and the ended screen clears after 2 seconds (`endedLinger`). For an outgoing call that ended unanswered, the screen stays until the person acts, swipes it down, the app leaves the foreground, or 60 seconds pass. It offers Call again (through `CallStarter`, so the night question applies), Voice message and Video.

Today `scheduleClear` removes the run, clears the session and gives the app its audio back together, after `endedLinger`. These split: the call's run and audio are released as soon as the call ends, and only the ended screen stays. The recorders must not start while the call still holds the audio, because `DailyVoiceAudioSession.configureForRecording()` throws while `isCallActive`, `StoryCamera` drops the sound while it is set, and audio started before the system lets go is the calling plan's "No sound after answering" mistake. So `CallEngine` gets `releaseAudio(of callID:) async -> Bool`, true once that call's run is removed, `CallAudio.queue` has drained and the system has deactivated that call's audio. When the system never activated that call's audio (an outgoing call that ended early, or the simulator's call system), it returns true without waiting. `CallAudio` tracks the system's activation apart from its own engine, because `stopEngine()` clears `hasSystemActivation` before `didDeactivate` arrives. It never releases a newer call. The buttons show a spinner until then, usually under half a second. After 3 seconds without the system's deactivation, Voice message and Video say "Still finishing the call. Try again in a moment." and record nothing.

If a call starts or rings while a voice note or video records, the recording stops and stays as a draft in the recorder, and the call takes the audio.

- Voice message: inline on the ended screen, reusing `DailyVoiceRecorder` and the composer's recording bar, sent with `ThreadChatService.queueVoiceMessage(subject: .couple, …)` followed by an outbox flush, as `NotificationQuickActionHandler.replyInChat` does without a view model (`NotificationQuickActions.swift:143-190`). The call's window does not get the app's environment, so nothing here uses `ThreadChatViewModel`.
- Video: a full-screen recorder on `StoryCamera`, front camera first, at most 30 seconds, sent as a `.video` attachment through the chat's media path. Built after the voice message.
- The missed-call row is written when the call ends, so what the caller sends lands right below it. No link is stored.

The caller keeps seeing "No answer" for a decline, as FaceTime and WhatsApp do. A reply is the partner's choice to say more.

### Decline with a reply

- In the app: the full ringing screen gets Message above Decline, as FaceTime has, and the ring pill's Decline gets a menu, "Decline and reply". Both show "I'll call you in 10 min", "Can't talk right now, text me" and "Write…".
- The reply is saved first. The phone saves a `declineCallWithReply` operation of its own kind in the outbox before anything goes to the server, so it survives a lost connection, a crash and a race with the ring. Its handler calls only `decline_call` with the reply and the operation's id, because the same client operation id on `send_thread_message` would fail the replay hash check (`clientOperations.ts:50`). `decline_call` creates the couple's chat thread if it does not exist yet, checks access as `insertThreadMessage` does for the reply, and ends a ringing call even when access has lapsed. One mutation ends the call if it still rings, writes the missed row, and writes the reply 1 ms after it, so the order in "Just us" is right. When the call no longer rings, because it ran out, was answered elsewhere or the caller hung up, the same mutation still writes the reply. The outbox retries with the same id, so a lost response never sends it twice.
- The caller's no-answer screen shows the saved reply from "Just us" ("Robin: I'll call you in 10 min") with Call again. No relay message carries it, so the caller never sees a reply that was not saved.
- The system's call UI has no reply action for apps: LiveCommunicationKit's actions are start, join, end, mute, pause, merge, unmerge, tones and translating (iOS 27.3 SDK). After a decline there, the app posts a passive local notification "Reply to Robin?" with the presets and a text reply (`UNTextInputNotificationAction`). Its category is registered in `PaeoniaNotificationCategory`, every action has `.authenticationRequired`, and it follows the person's Lock Screen detail setting. It goes away when "Just us" opens or after 10 minutes, and never follows a timeout or an answer on another device. A decline that reaches a phone woken only for the push runs inside `beginBackgroundTask` and posts the notification before the network call.
- Bug 3 is fixed in the same change: the missed-call push gets its own category with Reply only, and `reply()` accepts it.

## 4. Sleep call mode

### What it is

A moon in the call screen's top bar, while the call is under way, since the bottom row is full. Sleep mode belongs to the call, so either partner's tap puts both phones in it, and the other phone says "Robin turned on sleep mode". Each phone turns its own camera and screen share off. Turning a camera on leaves sleep mode.

`CallSession` gets `CallSleep`, which keeps two kinds of state apart:

- The shared mode: on or off and `endsAt`, with a version. Either phone may change it, the higher version wins, and equal versions go to the caller, as with `CallShareTurns`. The `sleep` relay message carries it.
- Each phone's own rest: resting, awake or unknown, with that phone's own counter. Only the phone itself sets it, in a `rest` relay message, and the partner keeps the newest counter it has heard. The partner's rest becomes unknown whenever their relay goes away, at a rejoin or a move to another device, and when sleep mode turns off, and it counts again only after a fresh `rest` message.

Both messages are sent again wherever `camera` is when the partner appears. The relay's reconnect every 10 minutes (`relay/src/room.ts`) changes neither phone's own state, it only makes each send its state again.

### The screen

The phone dims and locks as in any voice call, because that costs the least power and keeps a face or a hand from pressing End in bed. While Paeonia is open, `CallSleepScreen` covers the call screen: true black, this phone's time and the partner's time in a dim warm color, the partner's name and the timer. The partner's time shows only when their time zone is known. A tap shows mute, end and Wake up for 4 seconds. The clock moves a few points each minute for people whose Auto-Lock is Never. The app never changes `UIScreen.brightness`, because the change outlives the app until the phone locks.

### Audio and power

- Opus DTX is already on for every call (`CallCodecs.withOpusDTX`), so silence costs about one packet every 400 ms. RED sends no redundancy for an empty packet.
- Three power trims are candidates: capping the audio sender at 16 kbps (`maxBitrateBps`, no new offer), sampling stats every 10 seconds instead of 2, and stopping WebRTC's info-level logger. They are built only if the power runs below show a gain. Ptime and FEC stay, since changing them needs a new offer and an ICE restart. The 15 second heartbeat and the relay's ping stay, because the server's sweep needs them.
- Voice processing's own noise suppression stays on, with no filter added. Sleep mode does not suggest Voice Isolation, which "prioritizes your voice and blocks ambient noises" ([Apple support](https://support.apple.com/en-us/101993)) and would probably cut the breathing a partner wants to hear. The brief's "background noise filtered out" is iOS's standard processing.

### Ending by itself

This part is built last in sleep mode, after overnight logs from the phones show that the measurement works. A false end drops a call the couple wanted all night, with no sound by design.

A phone rests when it is plugged in (`CallDevicePower`) and its level has shown no sound for 30 minutes. Sound is two loud samples within a minute, so a cough does not count. The level is WebRTC's `totalAudioEnergy` over `totalSamplesDuration` for the sent audio (`CallQuiet`, a pure type). Nothing is recorded and no level leaves the phone. That level comes after iOS's voice processing, whose gain changes a quiet room's floor, and mute changes what it measures (`CallScreenAudio` turns the microphone's mixer down, and mute switches the audio track off). So a phone that is muted, misses samples, has its audio interrupted or replaces its audio engine is unknown, never quiet, and the quiet time starts again after it. A person who mutes keeps the call going. When both phones rest and each has heard the other's fresh `rest`, the caller's phone ends the call through the normal end path with `asleep`. `end_call` runs one at a time on the server, so a second end is harmless. A phone that is unplugged, hears sound, is unknown or loses the relay keeps the call. Snoring counts as sound, so a snorer's call lasts until the timer or the morning. The threshold is set from the overnight logs. Until then the phones log the level in `CallStats` without acting on it.

### Ending without a sound

While sleep mode is on, every end, the timer, the auto end, a drop, a reconnect that gave up, or the partner hanging up, plays no ended chime and no taps. `CallMachine` does not know about sleep mode today, so the engine passes it in and `finish` skips `sayGoodbye` and its 0.9 second wait. A heart from the partner plays no sound and no taps either. Each phone decides at the moment it would play, so a late message cannot wake anyone after the mode changed. The Call row in "Just us" says "Call · 7 hr 12 min · ended while you slept" (`end_call`'s `p_asleep`).

### Timer

Off, 30 minutes, 1 hour or 2 hours. `endsAt` travels in the `sleep` message, so both phones show "Ends at 01:30", and each runs a `CallTimer.sleep` that checks the date when it fires. The app keeps running while the call's audio is active, so the timer works on a locked phone.

### Phone checks

- Power: three 2-hour runs, unplugged on Wi-Fi: locked, the sleep screen with Auto-Lock off, and locked with a fan running. Battery per hour, audio kbps and packets per second. Silence should be about 2.5 packets a second.
- Threshold: the level for a silent room, a fan, a white noise machine, breathing at 30 cm, played snoring, speech at 1 m and the phone under a pillow.
- Breathing by ear at 30 cm and 1 m, in Standard and Voice Isolation, with the fan on and off.
- The auto end with a 3-minute test window: silent on both phones and in the system call UI, and kept by an unplugged phone, a noisy phone or a dropped relay.
- An alarm in the morning, locked on the speaker and with AirPods: its volume, whether the partner hears it, and the microphone recording again within 2 seconds after. People report alarms playing too quietly during FaceTime calls ([Apple Community](https://discussions.apple.com/thread/252140353)). This runs before sleep mode is built, because a quiet alarm would make a timer the default instead of Off, and the sleep screen would say so.
- A full night plugged in, direct and through TURN: reconnects, the hottest thermal state, and whether iOS ended the app.
- StandBy on a charging iPhone on its side during the call.

## 5. Knowing when to call

### "Want to talk?"

An ask is a row in "Just us" (`thread_messages.talk`: asked, answered or expired, with the answer and a time). `ask_to_talk` writes it and sends an alert with Now, In 10 min and Tonight. An unanswered ask counts toward the badge. A mutation scheduled at the ask expires it after 2 hours, since a query cannot read the clock.

- Now opens the app and starts a call through `CallStarter`.
- In 10 min and Tonight make a one-off planned call (below) whose reminder comes at the time itself. Tonight asks the answerer to pick a time on their own clock, and suggests one only from their own evening, so nothing reveals the asker's or the answerer's hidden night.
- When the time comes, both phones get a time-sensitive alert, "Time to call Robin", with Paeonia's ring sound and a Call action. Whoever taps first calls, and that rings the other phone. The brief asked for both phones to ring. A VoIP ring is only for a call that a person's phone starts ([PKPushType.voip](https://developer.apple.com/documentation/pushkit/pkpushtype/voip), [forum 817976](https://developer.apple.com/forums/thread/817976)), every VoIP push must report a call, and a call the server starts has no caller's phone to send the media.
- Time-sensitive alerts need the `com.apple.developer.usernotifications.time-sensitive` entitlement and an `interruption-level` branch in `buildAppApsPayload`. An ask goes out passive during the person's own quiet night and while that person has set themselves busy. A planned call's reminder at a time the couple picked stays loud at night, as `question_time_reminder` does in `LOUD_AT_NIGHT_KINDS`, and goes passive only while the person is busy. "Tonight" is a `.foreground` action, because picking a time needs the app. A call that connects answers any open ask, and the expiry job updates the badge (`queueBadgeUpdate`).

### One rule for the partner's time zone

The partner's time zone is shown only where `get_call_context` would show it, while they share their location. Without it, every part of this suite (the widget, the night question, a planned call, "Tonight", the next good time) shows only the person's own clock, applies only their own night, and shows no moon and no partner time.

### Free to talk or busy

`profiles.talk_status` (free or busy, until, set by hand or by Focus). By hand it lasts an hour, until 07:00, or until turned off. A dot on the partner's avatar shows it. While the partner is busy, Call asks "Robin is busy until 15:00. Call anyway?" with "Ask to talk instead". A Focus filter (`SetFocusFilterIntent`, "Show me as busy") sets it from a Focus. It needs no permission and says only what the person picked, and its parameter is optional so `perform()` runs with nil when the Focus ends ([forum 766761](https://developer.apple.com/forums/thread/766761)). `INFocusStatusCenter` is left out: it is one Bool, needs a permission prompt, and goes stale in the background. The Focus filter's `perform()` runs in the background with little time and may have no connection. It saves the change with a time in the App Group first, then sends it, and the app sends any unsent change the next time it runs, so a Focus that ended never leaves the person busy on the server.

### The next good time

`CallNightCheck.nextSharedDaytime(after:mine:partner:)`, with the same 22:00 to 07:00 night, computed per time zone so daylight saving is right, with unit tests. The night question adds "Robin's morning starts at 07:00 (15:00 for you)" and "Ask to talk then". With no shared daytime, it picks the edge of the person's own day that cuts least into the partner's night. While the partner's zone is hidden, it says nothing.

## 6. Inside the call

### Together

The bottom row becomes Mute, Speaker, Camera, Together, End in every call. Flip moves onto the person's own preview as a small button, where FaceTime has it. A `.medium` sheet offers today's question, a topic, drawing together, a game (a new `.gamesHub` link that opens the Games tab), and a memory. Each row closes the sheet and then shrinks the call to its bubble through `CallOverlayModel.openCallout`. The call's window has no app environment, so a topic or a memory opens the Topics or Memories screen in the app, and the `together` message goes when the person opens one there during the call. Games and drawing already tell the partner through presence. The question, a topic and a memory send a `together` relay message, and the partner sees "Robin opened today's question" with the usual tap to open. A memory opens the same memory and photo on both phones. Following each other's swipes is left out, because screen sharing already shows what one person sees.

### Heart tap

A double-tap (`SpatialTapGesture`, for the 40 point rule) on the partner's face in a voice call, or on their video in a video call, but not while the partner's screen is shared, where the first tap resizes the stage, and a "Send a heart" row in the Together sheet for VoiceOver and Switch Control. The first tap on a video still shows or hides the controls at once, and a second tap inside 0.3 seconds and 40 points sends the heart and puts the controls back, so single taps never wait. A `heart` relay message, at most 3 a second. The partner's phone plays two soft taps with Core Haptics and a heart that pulses once over the face or video and in the bubble, and VoiceOver announces it. Haptics cannot play in the background ([forum 676629](https://developer.apple.com/forums/thread/676629)), so with Paeonia in the background or the phone locked, a quiet heartbeat sound plays in the call's own audio engine, where game sounds play. Call hearts do not count toward the Us tab's hearts.

### Flip and zoom

The flip button on the own preview. A double-tap on the own camera flips only while it is the big video, with the same first-tap rule, because a double-tap on a preview would delay every swap. A pinch on the own camera, while the back camera has a zoom range, calls `setBackCameraZoom(start × scale)`, and the slider follows because it reads the same value. The pinch has priority on that view, and the swipe down that shrinks the call ignores two fingers. SwiftUI's `DragGesture` cannot see the second finger, so the pinch's state turns the drag off while it runs.

## 7. What a call leaves behind

### The call card

When a call ends, `endCall` stores the games played during it (from `game_turn_completed` events between the answer and the end) and the daily question answered in it. `memory_media` gets `call_id` with an index, because a call back's photos join the first call's memory, and `attach_memory_media` and its outbox payload take `p_call_id`, because today only the first photo carries the call. `couple_activity_events` gets an index by couple and time for `endCall`'s lookup. Only `get_thread_messages` adds up to 3 photo thumbnails (usable, not deleted, not held by moderation) and the memory id to completed call rows, so the thread list makes no extra reads. `ThreadChatCallRow` grows into a card ("Call · 42 min", stacked thumbnails, a game chip, a question chip) only when it has one of those, and stays the quiet row otherwise. A call still never marks the chat unread.

### Streak and recap

A call that lasts a minute counts as activity for both partners (`call_completed` in `ACTIVITY_KINDS`). Writing it when the call ends is too late: a call answered at 23:50 that ends at 07:00 ends after the streak's daily check has passed the day (`detectStreakBreak`). So the shared `answer()` in `calls.ts`, which `answer_call` and a join through `start_call` both reach, schedules a mutation for a minute after the answer, which writes the day if the call still runs, and schedules the next one for a minute into the next couple day, which writes that day too while the call runs and its heartbeat is fresh. Each write has a dedupe key of call, day and person, and runs in its own transaction, outside `endCall`, because a Convex mutation cannot undo half of a failed helper. A test covers a call across midnight. The recap adds the calls and their seconds, shown from an hour as "41 hours talking".

### Planned calls

Countdowns are date-only and remind at 09:00, so planned calls get their own table, `call_plans` (title, local time, the creator's time zone, a weekday or a date, weekly or once, skipped dates, the next time). Public functions save, skip one, delete and list, each tested against someone outside the couple. Each plan has a revision that every save raises. An internal function scheduled for the reminder sends each partner one time-sensitive reminder with a Call action, then schedules the next. A weekly plan reminds 10 minutes before, and a one-off plan from an ask at the time itself. The job carries the plan's revision and the occurrence, and does nothing when either changed, when the couple is no longer active or has no access, or when the occurrence was skipped. Its dedupe key is the plan, the revision and the occurrence. A local time that does not exist on a clock change day moves to the next minute that does, and a time that happens twice uses the first. The Us tab shows "Sunday call · in 2 days · 20:00", with "(14:00 for Robin)" only while the partner's time zone is shown. A call near the time marks it "Talked · 42 min". A missed plan sends nothing more, changes no streak and moves to next week.

## 8. Apple Watch, CarPlay and the Mac

- Apple Watch: not now. iOS does not pass a third-party call from the iPhone to the Watch, and Apple DTS said in June 2026 that watchOS has never supported it ([forum 834779](https://developer.apple.com/forums/thread/834779)). A Watch app would have to be its own client with its own sign-in, VoIP token and WebRTC, and LiveKit's WebRTC has no watchOS build. WhatsApp's Watch app shows calls and cannot answer them.
- CarPlay: test before building. CallKit calls show in CarPlay's call screen without a CarPlay app, and LiveCommunicationKit's behavior there is unverified. The test needs a car or Apple's CarPlay Simulator with a phone. A CarPlay app icon needs the `carplay-communication` entitlement, which Apple must grant, and its guide still asks for CallKit and `INStartCallIntent`.
- Mac: calls cannot ring in an iPhone app on a Mac ([forum 685428](https://developer.apple.com/forums/thread/685428)), and a Mac with a VoIP token would take every ring and fail. Mac and Vision Pro availability goes off in App Store Connect before release, an item on the release checklist since the plan's review.

## Build order

Each step lands as small signed commits on `feat/partner-calling-suite`, proven on the simulator or the phones before the next.

Every later step's phone test reads the new report fields, so they come first, and each step after that ends with its own check on the phones.

1. The three bugs. The declined-elsewhere and stale name fixes. The quality report's new fields and the camera's effect flags (section 2).
2. A baseline on both phones: the real-phone runs in section 2, the alarm test from section 4, and Netflix in a shared screen.
3. The shared start base and video from the start (section 1). It ends with a check on the phones of what answering a video call from the Lock Screen does, before any control or widget starts video calls.
4. Deep link, quick action, control and App Shortcut. The widget button test, then the widgets.
5. Missed and declined calls (section 3).
6. Inside the call: Together, flip, zoom, heart (section 6).
7. Sleep call mode without the automatic end, then overnight logs, then the automatic end (section 4).
8. The call card, streak and recap (section 7).
9. "Want to talk?" with one-off plans, then weekly plans, the next good time, free or busy by hand, and the Focus filter (sections 5 and 7).
10. The Voice Isolation notice once its threshold is set, the long side by side with FaceTime, the soak loop and the CarPlay test.
