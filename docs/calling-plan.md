# Calling decisions

Voice and video calls between partners. This file holds what the code can't say: decisions and their reasons, outside constraints, measurements, what is not built, and what no phone has checked yet. How each part works is in the code and its comments, in `ios/PaeoniaApp/Services/Calls/`, `ios/PaeoniaApp/Features/Calls/` and `backend/convex/calls.ts`. Change a decision here in the same change as the code.

## Ground rules

- Every way to start a call from outside the app opens the app. No Apple source shows an intent starting a call from the background, a background CallKit start failed with `requesttransaction` error 6 and Apple DTS pointed to the app ([forum 766125](https://developer.apple.com/forums/thread/766125)), and the microphone question can't show in the background ([forum 769549](https://developer.apple.com/forums/thread/769549)).
- Nobody's camera turns on without their own tap. A video call turns on the caller's camera. The partner answers with it off unless they tap "Answer with video", which a voice call offers too (the developer, 2026-12-02). The system's Answer has no video flag.
- Never call calls "private". The media is DTLS-SRTP and the keys travel through Paeonia's server.
- The developer does not want SharePlay.
- A request that leaves the app or meets sign-in, pairing or the paywall is dropped without a word. A call never rings later by surprise. Behind a sheet with unsaved work a request waits, within its deadline, until the person closes the sheet, because dropping it there looked like the app ignored them (the developer, 2026-12-03).

## Starting a call

- A tap on the phone button opens a menu and never rings by itself, because the developer was annoyed by accidental calls in other apps (2026-11-22). Actions that are already deliberate stay one tap: rejoining, "Call back" and "Call again". There is no hidden long press.
- A link is not the person's tap, because any app can open it. `paeonia://call` by itself never dials, answers, rejoins or turns on a camera. It opens a screen that waits for the person's tap, or the running call.
- At night on the partner's clock (`CallNightCheck`) Call asks first and names the next good time for both. The partner's time shows only while they share their location unpaused, because it tells roughly where they are. The phone button's menu asks in place, with the partner's time. Every other start, such as Call back, Recents or Siri, asks with the alert (the developer, 2026-12-03).
- After iOS closes the app during a call, the partner's phone and the server wait well past 30 seconds for it, because reopening after an install took most of 30.

## Outside the app

- The call's handle value is the partner's shown name, not an id. The system call UI shows the value and ignores the display name (FB24933340), so an id showed as a long UUID. A couple has one partner, so a call back to the partner's current name, or to the name their last ring showed, calls them. Any other name, such as one from before a nickname change, is refused, and the screen offers Call again, which calls the partner by the name they have now (the developer, 2026-12-03). Recents keeps the name after sign-out or leaving, because the app can't remove entries. The developer accepted that.
- In a Recents entry's detail screen the call buttons stay grey until the partner's card is in Contacts, because that screen is a contact card with no number or address.
- The app reports every incoming call to the system when it starts ringing, even while the app is open, so an open app rings twice: its own pill and the system banner. The developer accepted that. Reporting only at the answer made iPadOS cover the app with its full-screen call UI when its call service had to start first (2026-11-17). Apple's Speakerbox shows the same banner on iOS 27.3 (FB25698574).
- A caller's call that ends before it connects, whatever the reason, ends with an `EndConversationAction`, as if the caller hung up. Any other end reason makes iOS show its own "Paeonia Audio unavailable" sheet, which a declined or unanswered call showed, and which would cover the app's own reason after a failure too (2026-12-03).

### Contacts card

The person can add the partner to Contacts so calls show the partner's photo and name and the card's buttons call in Paeonia (the developer's choice, 2026-11-22). Nine rounds on the developer's iPhone found how iOS behaves:

- Recents finds a card only by an email address or a phone number.
- The call system lists email handles, so Paeonia shows under the call buttons of every contact with an email address, as X does. A call to anyone else gets "You can only call your partner". The developer accepted that.
- The app donates no `INStartCallIntent` interactions, because each one added another identical row to the card.
- With limited Contacts access iOS refused to add rows to an existing contact ("Record is read-only"). Some contacts, such as an emergency contact, refuse even with full access.

### Siri, controls and shortcuts

- Siri needs the Intents extension `PaeoniaSiriCalls`, because iOS lists Paeonia as a call provider, and without a handler "Ring Henrik i Paeonia" placed a Phone call to a different Henrik in Contacts.
- The app asks for Siri once, after a call that connected ends. The Contacts card is offered after the first such call, Siri after the next (the developer's order).
- The App Shortcuts stay beside Siri, because they serve Shortcuts, Spotlight and the Action button and need no Siri permission.
- The call control may show the partner's name, because a locked phone already shows it for an incoming call.
- On a cold launch UIKit hands quick actions only to the scene's connection options ([forum 656997](https://developer.apple.com/forums/thread/656997)), so a scene delegate leaves the request.

## Ringing and connecting

- A VoIP push goes out only for a ring, never for a cancel, with no retries, because every push must report a call and a late ring is worse than none. Report the call first and call PushKit's completion only after the report returns. In iOS 27.1 PushKit runs its kill check inside that completion handler (read from the disassembly, 2026-11-15). Check again when iOS changes PushKit.
- The call connects while it rings, so sound starts about as soon as someone answers. A ringing device takes the offer and gathers candidates but sends nothing until its person answers and the server accepts. So no sound leaves a ringing phone and only the answering device connects. The partner's ringing devices learn the caller's IP address before the answer, which the developer accepted (2026-11-16). One plain peer connection answers one device. Signal needed a WebRTC fork for more, and two ringing devices that both set an answer could make the caller replay the other's DTLS handshake.
- A declined call reads "No answer" to the caller, the same as a ring that ran out, but the ring still stops at once. Only the person called sees "Declined call", and the data export leaves the reason out of the caller's copy. A decline on one device ends the person's other devices as "Declined on another device", not missed. A ring the partner's phone could not take, such as an answer on the Lock Screen with the microphone already refused, tells the caller "Their phone couldn't take the call" and offers the no-answer actions, because it was no decline. The partner's phone posts a notification that opens Settings, because nothing on a Lock Screen says why the call stopped (the developer, 2026-12-03).
- When the partner's phone comes back with new DTLS keys, the phone that kept the call starts a new peer connection. WebRTC's own DTLS restart connected only sometimes, and never while the old connection stayed open, as after a crash (two connections in one process, 2026-11-20).
- Media goes only through TURN while the person has paused location sharing, so a person hiding where they are never gives the partner their IP address. Everyone else connects directly, because relaying everyone who doesn't share would send most calls through Cloudflare TURN, which Paeonia pays for. When Cloudflare fails, calls fall back to STUN, and only a person who must relay is refused, so a TURN outage doesn't stop all calls. That person is told it is because their location is paused, so they know what would let a call through (the developer, 2026-12-03).

## Audio

- Nothing in the app calls `setActive` during a call. Audio started before the system activates the session gets torn down. The one exception is WebRTC's `LKRTCAudioSession`, which must hear of the system's activation (`audioSessionDidActivate`). Otherwise, after an interruption, its own count reaches zero and it deactivates the call's audio mid-call (0 kbps for 20 seconds in a test).
- Holding a speaker call to the ear moves it to the earpiece, after the speaker blasted the developer's ear in a mall (2026-11-22). Sleep mode never moves a speaker call to the earpiece, because a phone laid face down to darken the room covered the sensor and took the partner's breathing to an earpiece pressed into the mattress (the developer, 2026-12-03).
- The engine starts once with voice and microphone together. Started for the voice alone it restarted a moment later and cut off the connected chime.
- A call rings only through the system, with Paeonia's ring as its ringtone, also while the app is open, so the ring/silent switch decides and the app never touches the call's session for it.
- A cellular call ends the Paeonia call. There is no hold.
- Game sounds play inside the call's audio engine, so they reach the speaker, earpiece or AirPods at normal levels during a call. No other audio touches the session. A call that starts while a voice note or video records stops the recording and keeps the take as a draft.

## Video

- Video sends at full quality on every path, TURN included, because the developer chose the picture over the TURN bill (2026-11-17).
- At `critical` heat, or once the battery runs low unplugged during the call, the call offers to turn the camera off. A call started on a low battery doesn't offer it, because the person chose video on that battery (the developer, 2026-12-03). Lowering the video already at `fair` was measured and turned down (the developer's call, 2026-12-03): a cool DevPhone forced to 720p at 24 used about a fifth less CPU on video, but only 9% less for the whole call, because the system's call audio and the compositor stay the same. A FaceTime video call between the same two phones used about as much CPU as a Paeonia one, audio included.
- A camera the partner shows small captures and sends less (the developer's call, 2026-11-30), because in a video call over Ludo both iPhones reached `serious` and the camera's capture took 17 to 27% of a CPU core while each showed the other only as the bubble. During a share only the partner's size counts, so a sharer's face is small unless the partner makes it their big video (the developer, 2026-12-03). Both cameras keep their format at any size and only send less, because restarting the pair froze both for 1 to 4 s at each look at another app (CallStats, 2026-12-01).
- In a video call both iPhones reached `serious` with the compositor taking about half a CPU core, so the call screen draws nothing over live video that must be redrawn from the video's pixels on every frame (Instruments, 2026-12-03). A preview's shadow comes from its shape. The call screen's controls and pills have a plain dark fill instead of Liquid Glass. The person's small preview shows each frame with the partner's next one while the partner's video comes at least every 60 ms, so the screen draws about 24 times a second instead of 54. While the full call screen covers the app, the app's views hide and its map, hearts and game cards stand still. A finger on the call screen brings the app back before anything can show it.
- On screen the call follows iOS's orientation, so Portrait Orientation Lock keeps the call upright, because a person lying on their side would show sideways (the developer, 2026-11-29). When gravity holds the phone another way, the full call screen offers a turn button, as Android does when auto-rotate is off. The button never hides while offered, and a tap on it never shows or hides the controls, because a button that hid with the controls or after five seconds was no use (the developer, 2026-12-02). In the background, where iOS stops reporting the hold, the accelerometer stands in, because Core Motion delivers there while the call keeps the app awake (Apple DTS, [forum 841001](https://developer.apple.com/forums/thread/841001)).
- While the front camera runs, the person's face decides the hold before gravity, because gravity says how the phone hangs and the call needs how the person looks at it: lying on one side with the phone along the face, gravity said a quarter turn and the face none (face probe, 2026-12-03). The back camera films the world, so its picture keeps gravity's hold.
- On a phone on its side the top bar runs along the edge that is the top to the person, and the camera row stays on the call's buttons' lines, because along the bottom edge it floated off them (the developer, 2026-12-02). Turned, only the chevron shrinks the call, because a drag down the screen runs sideways to the person and took the call away at a drag across the picture (the developer, 2026-12-01).
- The front camera is the square one wherever the phone has it. It crops the square sensor to the shape the partner's screen shows it in, so the partner's picture fills the screen whichever way either phone is held (the developer, 2026-12-03). Each start first puts the crop back to the whole sensor on LiveKit's capture session queue, because AVFoundation throws when the output size doesn't match the crop, and switched on the camera device queue the first flip to both cameras ended the app (2026-12-03). The back cameras keep their one shape, because filling another shape would cut their picture digitally and lose the view it cuts.
- A camera held the other way from the screen shows whole over a darkened, blurred fill of the same video, as Photos and FaceTime do, because flat plum bars beside a narrow band looked unfinished (2026-12-01).
- There is no both-cameras button, as in FaceTime (the developer, 2026-11-30). The back camera always comes with the front one, back main and front as the inset, and flip goes from the front camera to both and back. Heat and Low Power Mode drop the second camera without a tap, and it comes back only with the person's next flip, because nobody's camera turns on without their own tap (the developer, 2026-12-03). Only one phone sends both at a time, as in FaceTime, where a second phone's back camera cancels the first's (the developer, 2026-11-30). The phone that starts sending both last keeps them, and the other's do not come back by themselves when the partner stops (the developer, 2026-12-03).
- Both cameras follow FaceTime's split, measured from the developer's FaceTime screenshots (2026-11-30). `CallTileArrangement` holds the geometry. In the strip the square front camera has no cap and the pair fills the screen edge to edge, because margins beside the front camera's picture looked like black bars (the developer, 2026-12-03). Every view of a camera shows the same crop, so the viewfinder shows exactly what the partner sees. The crop happens in the view, because cut at capture the partner's picture zoomed while it waited for the first uncut frame (the developer, 2026-12-02). A preview of the person's own two cameras shows the main one alone, as FaceTime's own preview does, because an inset large enough to see covered half the preview (2026-12-01). The developer chose sliding the back camera in over FaceTime's spin, which on two phones hitched and turned the whole receiving screen with nothing landing in place (2026-12-01).
- The back camera keeps its zoom for the whole call, through a flip to the front camera and back, because LiveKit's capturer resets it at every start (the developer, 2026-11-30). While the person's own camera is the big video a tap focuses there, as in the Camera app, and the controls stay, because that is when they most likely want the zoom, the flashlight or the flip button (the developer, 2026-11-30).
- Picture in Picture runs during every call, voice too, from the ring of an outgoing call, so the person still sees where the partner is and a camera the partner turns on shows at once. It can't start once the app is in the background, so a caller who left during the ringback had no window. Its button back to the app returns to what was on screen, and opens something only while the window says "Your turn" or what the partner opened from Together, because opening where the partner was closed whatever the person had open (the developer, 2026-12-03).
- Presence keeps running in the background during a call so Picture in Picture can show where the partner is, while the person still counts as away. Picture in Picture draws its words and badges at one set size and scales them with the window, so they look the same in every window (the developer's call, 2026-11-30).
- While the partner waits in a game where it is this person's turn, Picture in Picture says "Your turn" with the game's picture and stays open, because that is why they opened it during the call (the developer's call, 2026-11-30).
- While the controls show, the partner's place is small in the line with the call's timer, because as a pill over the video it crowded the previews and covered the partner's face in every spot tried (the developer, 2026-12-01). While the controls hide it is the pill on the bottom edge, because a place that shows everywhere else in the app must not disappear here (2026-11-27).
- A voice call dims the screen as usual, and so does the app under a sleeping call's bubble, which stayed lit all night (the developer, 2026-12-03).

## Screen sharing

- ScreenCaptureKit captures inside the app with the system's picker. There is no broadcast extension, so its 50 MB limit and frame socket go away.
- The `screen-capture` background mode keeps a share running outside the app. Without it the stream stops with error -3824. The App Review notes must say it sends the person's screen to their partner after they pick it (guideline 2.5.4). If App Store Connect rejects it as an invalid value, as it did until August 2026, file feedback.
- A share is never turned by gravity, because a background app can't tell whether the app on screen is drawn sideways, and turning by gravity turned the home screen, TikTok and Messages sideways for a partner lying in bed. The partner's screen offers a turn button instead (the developer, 2026-12-02).
- The screen goes through a plain video source, not WebRTC's screen-sharing mode. Paeonia's first share arrived at 1 to 5 frames a second, and the probe measured 10 direct and 4 on TURN.
- The H.265 encoder's per-frame bit cap reaches LiveKit's private `_compressionSession`. It silently does nothing if LiveKit renames that field.
- One partner shares at a time, as in FaceTime, and a screen never vanishes without a word: a sharer whose share was taken over, and a viewer whose partner stopped, are told (the developer, 2026-12-03).
- A share that ends without the person's own tap says why, and a share that is starting can be stopped from •••, so a stuck start is never a dead end (the developer, 2026-12-03).
- Sharing shows everything, nicknames included. The picker says the whole screen is shared. The shared screen also contains the partner's own video, because iOS can't exclude a window. The developer turned down showing a photo instead (2026-11-16).
- A tap on the partner's shared screen hides the controls and the person's own preview and fills the display with it. The partner's camera stays in the corner over it, as in FaceTime, so their face never leaves while they show something (2026-11-29). It stays full through a reconnect, its picture blurred while it waits, because popping the controls back for a short drop undid the person's tap (the developer, 2026-12-03).
- A share sends the shared apps' sound too, mixed with the microphone, and still sends it while the person is muted. While muted, the sharing notice says the screen's sound is still shared, because a person who mutes expects silence (the developer, 2026-12-03).
- Streaming apps probably show black. Paeonia offers no way to watch them together. A synced countdown was dropped on 2026-11-23, because Paeonia can't control another app's player, so the two drift apart. Watching together comes back only as video Paeonia plays itself.

## Inside the call

- Drawing together needs no feature, because the call keeps running while people move around the app.
- Message sits in the call's buttons, and a swipe in from the full call screen's right edge opens "Just us" too, because the developer found Chat in the ••• menu too slow for sending a photo or a link (2026-12-03).
- Together offers today's question, a topic, drawing, a game, a memory and "Send a heart". It is the only way to send a heart in a call: a double-tap on the person's own camera flips it. A live topic round is a mode of Topics that exists only during a call. It is not a game kind, so it has no Games card, history or score. It skips questions that need a voice note or a photo, because the call holds the microphone. A private topic is never named to the partner.
- A round on screen is a place of its own, so the partner's pill says "Answering Travel" and a tap joins it. Today's question is a place too. The picker, the letters and every other sheet stay the tab under them, because they would give a surprise away. An open round follows the partner's next question, and when both phones move at once they end on the caller's, because each followed the other's and they ended swapped (the developer, 2026-12-03).
- What the partner opens from Together, and any topic or memory they open during the call, stays on the call until this person opens it, closes it or is already there, and no later notice replaces it. Each tap in Together tells the partner again, so a second "Today's question" is a nudge (the developer, 2026-12-03). A round invite is the one that asks for something, so it has Join and plays the nudge with a light tap, never in sleep mode.
- Hearts travel only on the relay. They never reach the server and don't count toward the Us tab's hearts. Haptics can't play in the background, so there a quiet heartbeat sound plays in the call's engine instead.
- A minimized video call's bubble has no mute or end button, because they take too much room over the app (the developer, 2026-12-03). The voice bubble keeps both.
- Flip is always the last button of the row above the call's buttons, in every camera state and never on the preview, so it is one place to look for (the developer, 2026-11-30). A double-tap flips only the person's own camera while it is the big video. Anywhere else a tap toggles the controls at once, because two quick taps on the partner's face turned on the back camera and showed the room (the developer, 2026-12-03).
- Share your screen and Sleep mode sit in the top bar's ••• menu, so the bar stays calm. While the controls hide, the zoom slider stays with the flashlight and flip buttons while the back camera runs big, because those three belong together (the developer, 2026-12-01). The status bar hides with the controls, as in full-screen video in iOS and FaceTime, so the photo button's corner stays clear of the battery. Turned, the pill centers on the gap between two pictures, because the screen's middle put it on the wider picture's face (2026-12-01). Nothing comes near the Dynamic Island or the notch, whichever way the phone is held, because the turn buttons and the pill beside the photo button ran under the island (2026-12-03). The person's own preview starts in the bottom corner away from the call's buttons, so it never covers the flip button.
- The darkening behind the controls is light, because the old, heavier one looked dark over a bright picture next to FaceTime, whose screenshots show none (the developer, 2026-11-30).
- A call within an hour of the last one joins its call photo memory, so a dropped call and its call back make one memory. The developer chose that over one memory per day, because a day mixes calls and partners in different time zones disagree on the day.
- A call photo is the call's stage as the person arranged it, with plum around, and every photo has one shape, so the memory's photos all match. The shutter stays in the top trailing corner when the other controls hide (the developer's choice, 2026-11-30).
- A call photo's clip has the call's sound, both voices, as the developer asked (2026-11-26), and a shared screen's sound as the partner hears it. A muted microphone records silence. As in the Photos app, the play as a photo scrolls into view is silent, and a hold, the Live badge or VoiceOver plays it with sound. Photos taken before the change stay silent, because their sound was never kept.
- A call photo, and a screenshot taken while the partner's shared screen shows, tell the partner. Their call says so, and Picture in Picture flashes white and shows a badge in its top corner while the notice lasts, a shutter button for a photo and a viewfinder for a screenshot (the developer's choice, 2026-11-29).

## Sleep mode

- Sleep mode is for a couple who fall asleep on a call. It belongs to the call, so either partner's tap turns it on or off for both.
- Wake up wakes only the phone it is tapped on, because one partner getting up lit the other's screen, started their hearts buzzing and made the end sound play (the developer, 2026-12-03). The mode stays on for the call, with its timer, its silent end and the cameras' limits. The ••• menu then offers sleep mode again for this phone and turning it off for both.
- A camera stays as its person left it, because some people want it on while they sleep (the developer, 2026-11-22).
- The screen stays on with a dim moving clock, because people turn on the mode to keep each other on screen.
- A call in sleep mode ends silently, however it ends. Only an end nobody tapped for is marked "ended while you slept". The server's own ends write a plain row, because they can't know the mode.
- The timer travels as seconds left, not a time. A phone with a slow clock ended the call early for both.
- Voice Isolation would probably cut the breathing a partner wants to hear, and no app can change the microphone's mode. So while it is on, the sleep screen says so and opens with a button to the system's microphone modes.

## After a call

- An ended screen that offers something to do or read (no answer, a refused microphone, a failure, a dropped call's Call again) stays long enough to act on, and opens full when the call was small, because 2 seconds was too short to tap Open Settings and only the full screen offers what to do next (the developer, 2026-12-03).
- A missed call sends a push under the Messages switch with "Call back" and "Send a message". Call back opens the app and calls through the usual start, with video after a missed video call (the developer, 2026-12-03). A completed call writes a quiet row that never marks the chat unread, and grows into a card when it left photos, games or a question.
- LiveCommunicationKit has no reply action (iOS 27.3 SDK), so a decline on the Lock Screen posts a local "Reply to Robin?" notification.
- Every call sends a quality report whatever the person chose about usage statistics (the developer, 2026-11-16), so call quality can be read without the dashboard. It holds no content, location or device id, and the privacy policy describes it.

## Knowing when to call

- "Ask to talk" rings nobody. Answers are Now, In 10 min and Tonight. A reminder is a time-sensitive alert with a Call button, not a VoIP ring, because a VoIP push must report a call that a person's phone starts. Now under an ask and Call under a reminder ask neither the busy nor the night question, because the two already agreed to talk then (the developer, 2026-12-03). An ask from the night question waits to alert the partner until their morning. Its row shows in their chat at once, but asks for no answer and makes the chat wait only from then, and the asker's row says when the alert goes (the developer, 2026-12-03).
- Planned calls get their own table, because countdowns are date-only.
- Busy comes by hand or from a Focus filter. The Focus filter runs with little time and maybe no network, so it saves to the App Group first, and the newest phone time wins on the server. A Focus changes nothing while a busy set by hand lasts, so a Focus that ends never clears "Until I turn it off" (the developer, 2026-12-03).

## Testing

The simulator has no system call UI and gets no VoIP pushes. Two simulators on a local backend cover start, answer, decline, end, the messages reaching "Just us" and sleep mode. Recents, Siri, the Lock Screen, AirPods, network changes, screen sharing and anything with two devices of one person need the phones.

## Not built

- Home Screen and Lock Screen widgets that call. A one-button debug widget (`CallButtonTestWidget`) must work on a phone first, because developers report widget `Button(intent:)` doing nothing ([forum 777065](https://developer.apple.com/forums/thread/777065)). If it fails, the Lock Screen widget gets no call button, the small widget opens "Call Robin?" through the deep link, and only the medium widget uses `Link` buttons with a token kept in the App Group.
- Sleep mode's automatic end. When both phones are plugged in, have heard no sound for 30 minutes and have heard each other's fresh rest, the caller's phone ends the call as asleep. It waits for overnight logs, because a false end silently drops a call the couple wanted all night. The loud level, −50 dBFS, is a first guess.
- A one-time Voice Isolation offer when the room is loud. No app can pick the microphone mode ([forum 829792](https://developer.apple.com/forums/thread/829792)).
- Power trims for long calls: a 16 kbps audio cap, slower stats and no info-level WebRTC logging. Build them only if power runs show a gain.
- A soak loop in `scripts/devices` for the targets: 99% of answered calls with sound both ways within 2 seconds (median under 0.7), sound back within 2 seconds of a network change (95th percentile 5), and a one-hour video call that never reaches `critical` and uses at most 1.2 times FaceTime's battery.
- Apple Watch: not now. watchOS has never taken a third-party call from the iPhone ([forum 834779](https://developer.apple.com/forums/thread/834779)), and LiveKit's WebRTC has no watchOS build.
- CarPlay: test before building. LiveCommunicationKit's behavior there is unverified, and a CarPlay app needs the `carplay-communication` entitlement.
- Mac: calls can't ring in an iPhone app on a Mac ([forum 685428](https://developer.apple.com/forums/thread/685428)). Availability goes off before release (`docs/mvp-release-checklist.md`).

## Needs a phone

None of these has run:

- The controls, cold, warm and locked, with App Lock on and off. Siri in English and Norwegian. The quick action gone after sign-out. Whether Recents now sends `INStartCallIntent`.
- A video call from the Lock Screen: "Paeonia Video", the camera staying off, video marked in Recents, a call back that starts video.
- Locked ringing, AirPods and car routes, Wi-Fi changes, an alarm or Siri mid-call, Reset Media Services, and the side button with the call on the receiver ([forum 852594](https://developer.apple.com/forums/thread/852594)).
- A voice call answered on the Lock Screen or from a banner, then held to the ear: whether it moves from the speaker to the earpiece, because iOS may tell only an app on screen that the phone is at the ear. If it stays on the speaker, a call answered outside the app starts on the earpiece.
- Voice and video messages right after an unanswered call, and "Reply to Robin?" after a Lock Screen decline.
- An outgoing call that ends before it connects (offline, a server refusal, the connect timeout, the partner hanging up while it connects) with no "Paeonia Audio unavailable" sheet. A Lock Screen answer with the microphone refused: the caller's "couldn't take the call", and the notification opening Settings.
- Both partners calling at once: whether the partner's push, landing while this phone's own start is in flight, flashes an incoming call and leaves a missed call in Recents. PushKit makes the app report every VoIP push, so the code can't rule it out.
- A share with banners, a password field and Netflix on screen.
- A turned phone with the camera on, with Portrait Orientation Lock on and off.
- A share from a phone lying on its side, with a portrait app and with a landscape one: the turn button on the partner's screen, the share turning and back, a photo and its Live clip of the turned share, and Picture in Picture.
- Sleep mode overnight: screen, silence, timer, power, level thresholds, an alarm, and a night with cameras on.
- Tap to focus on the person's own big camera, front and back, held upright and turned, landing where the tap was. The back camera's zoom after a flip to the front and back, and after a swap between preview and big video.
- Both cameras: flip to both and back, on the sender's and the partner's screen, with no hitch as the back camera starts (the `camera timing` lines in `CallStats`), a swap of the main camera, heat and a share narrowing them to one and back, the partner's screens following the main lane, and the power a paused second camera costs. The main picture turning wide as its phone turns and the strip changing with each screen's turn, a lone camera following the strip while the partner sends both, and a tap to focus landing through the crop.
- Both cameras in Picture in Picture and in a call photo: the window's shape and its source while the partner swaps their main camera, and the photo's pictures, inset and Live clip against the screen, upright and turned.
- "Your turn" in Picture in Picture, from the partner's move to the window, with the app in the background, and the badges clear of the corner at the smallest window.
- A camera the partner shows small: 640x480 while they play with the bubble or watch Picture in Picture, 1080p again as they open the full call screen and how long it takes to look sharp, and no restart for a look away shorter than ten seconds. With both cameras on, the pair's small multi-camera formats and that both lanes restart together.
- The square front camera with turned phones: each phone's picture filling the other's screen upright and turned, alone and beside the back camera.
- A share from a phone lying on its side while its face decides: the partner's share turning by itself with no button.
- A screenshot taken in another app while the partner's share plays in Picture in Picture, and a screen recording during a share: whether the partner hears of either, because iOS may tell only an app in front.
- Locking a sharing phone: whether ScreenCaptureKit stops the stream, so the call says sharing stopped, or keeps resending the last frame to the partner.
- VoiceOver on the call screen's name block, voice and video: whether the place beside the call's time still opens where the partner is, because the block reads as one element. If it doesn't, give that element the place as an action.

## Open questions

- How loud an alarm is during a sleeping call, and whether the microphone records again within 2 seconds. If the alarm is too quiet, the timer's default becomes a time.
- Whether the partner hears game sounds through the echo canceller.
- Whether score, call, chat and "•••" fit every game toolbar on the smallest iPhone.
- Whether notification banners show in a shared screen.
- Whether ScreenCaptureKit ever marks a turned phone's frames with `SCStreamFrameInfo.videoOrientation`. `CallStats` logs what it marks.
- How a video call turns on the foldable iPhone Duo. The simulator turns the whole call a quarter turn. A council on 2026-11-18 chose to change nothing until a real Duo shows it. The candidate fix is `AVCaptureDevice.RotationCoordinator`'s angles. `CallCameras` also doesn't know the Duo's inner and outer ultra wide camera types (iOS 27.1).
