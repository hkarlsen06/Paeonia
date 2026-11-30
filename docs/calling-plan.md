# Calling decisions

Voice and video calls between partners. This file holds what the code can't say: decisions and their reasons, outside constraints, measurements, what is not built, and what no phone has checked yet. How each part works is in the code and its comments, in `ios/PaeoniaApp/Services/Calls/`, `ios/PaeoniaApp/Features/Calls/` and `backend/convex/calls.ts`. Change a decision here in the same change as the code.

## Ground rules

- Every way to start a call from outside the app opens the app, and every start goes through `CallStarter.start`, so the night question, rejoin, answering a ringing call and "already in a call" always apply. No Apple source shows an intent starting a call from the background, a background CallKit start failed with `requesttransaction` error 6 and Apple DTS pointed to the app ([forum 766125](https://developer.apple.com/forums/thread/766125)), and the microphone question can't show in the background ([forum 769549](https://developer.apple.com/forums/thread/769549)).
- Nobody's camera turns on without their own tap. A video call turns on the caller's camera. The partner answers with it off unless they tap "Answer with video". The system's Answer has no video flag.
- Never call calls "private" or "end-to-end encrypted". The media is DTLS-SRTP and the keys travel through Paeonia's server.
- No SharePlay. The developer does not want it.
- A request that leaves the app or meets sign-in, pairing or the paywall is dropped without a word. A call never rings later by surprise.

## Starting a call

- A tap on the phone button opens a menu and never rings by itself, because the developer was annoyed by accidental calls in other apps (2026-11-22). Actions that are already deliberate stay one tap: rejoining, "Call back" and "Call again". There is no hidden long press.
- In a game toolbar the order is score, call, chat, then "•••".
- A start from outside the app's screens (Recents, Siri, controls, quick action, App Shortcut, a `StartConversationAction` the app did not ask for) leaves a `CallStartRequest` that waits in memory and never outlives the app's run. It may start its call for 30 seconds after it is taken and 60 after it was made, so a cold launch or App Lock does not use up the 30 and nothing waits forever. It is checked again right before the call rings.
- A link is not the person's tap, because any app can open it. `paeonia://call` by itself never dials, answers, rejoins or turns on a camera. It opens a screen that waits for the person's tap, or the running call.
- The microphone and camera questions come before the call screen, so a refused start leaves no call behind.
- At night on the partner's clock (22:00 to 07:00, the same night quiet pushes use) Call asks first and names the next good time for both. The partner's time zone shows only while they share their location unpaused, because it tells roughly where they are. Every calling surface follows that one rule, and without it the app shows no partner time and does not ask.
- Calling during a call you are in takes the call to the phone you tapped on, as FaceTime's handoff does. Nothing rejoins without a tap, so the microphone never turns on by itself. After iOS closes the app the partner's phone waits 60 seconds and the server 75, because reopening after an install took most of 30.

## Outside the app

- Calls ring on the system call UI with Paeonia's own ring, and show in Recents.
- The call's handle value is the partner's shown name, not an id. The system call UI shows the value and ignores the display name (FB24933340), so an id showed as a long UUID. A couple has one partner, so a call back to the partner's current name, or to the name their last ring showed, calls them. Any other name, such as one from before a nickname change, is refused. Recents keeps the name after sign-out or leaving, because the app can't remove entries. The developer accepted that.
- A tap on a Paeonia call in Recents arrives as a user activity, never as a `StartConversationAction`. On iOS 27 it came as the deprecated `INStartAudioCallIntent` (device logs, 2026-11-22), so the app reads all three intent types. In the entry's detail screen the call buttons stay grey until the partner's card is in Contacts, because that screen is a contact card with no number or address.
- The app reports every incoming call to the system when it starts ringing, even while the app is open, so an open app rings twice: its own pill and the system banner. The developer accepted that. Reporting only at the answer made iPadOS cover the app with its full-screen call UI when its call service had to start first (2026-11-17). Apple's Speakerbox shows the same banner on iOS 27.3 (FB25698574). The flag that hides it, `CXCallUpdate.shouldSuppressInCallUI`, is private, so it stays unused.
- A caller's call that the partner declined or didn't answer ends with an `EndConversationAction`, as if the caller hung up. Any other end reason makes iOS show its own "Paeonia Audio unavailable" sheet.
- The ring's push carries `caller_name`, the name the person called has for the caller, because the local store may be unreadable on a locked phone and a cached name went stale after a nickname change.

### Contacts card

The person can add the partner to Contacts so calls show the partner's photo and name and the card's buttons call in Paeonia (the developer's choice, 2026-11-22). Nine rounds on the developer's iPhone settled the shape:

- The card gets an email row from the partner's id prefix at `call.paeonia.no`, which no mail server answers, and a social profile naming Paeonia's bundle id. Recents finds a card only by an email address or a phone number. The bundle id in the profile (`x-bundleidentifiers`, written through a vCard because `CNSocialProfile` can't set it) is what makes the card's message button offer Paeonia.
- The call system lists email handles, so Paeonia shows under the call buttons of every contact with an email address, as X does. A call to anyone else gets "You can only call your partner". The developer accepted that.
- The app donates no `INStartCallIntent` interactions, because each one added another identical row to the card.
- Adding rows to an existing contact needs full access. With limited access iOS refused to save ("Record is read-only"). Some contacts refuse even with full access, such as an emergency contact, and then the app makes a new card and explains how to merge.
- Paeonia never deletes a card the person made theirs. Once a card holds anything Paeonia did not write, the app stops writing name and photo and removal takes off only its two rows. Sign-out, leaving and deleting the account remove Paeonia's card or rows.

### Siri, controls and shortcuts

- Siri needs the Intents extension `PaeoniaSiriCalls`. iOS lists Paeonia as a call provider, and without a handler "Ring Henrik i Paeonia" placed a Phone call to a different Henrik in Contacts. The handler resolves any name to the partner, places no call, and hands the call to the app (`continueInApp`). It requires an unlocked phone, because the app starts calls only on screen.
- "Use with Siri requests" stays off until the app asks, and while it is off Siri never asks the handler. The app asks once, after a call that connected ends, and the Contacts card is offered after the first such call, Siri after the next (the developer's order).
- App Store Connect requires example phrases for an `INStartCallIntent` handler in every language (ITMS-90626), which `AppIntentVocabulary.plist` provides.
- The App Shortcuts stay beside Siri, because they serve Shortcuts, Spotlight and the Action button and need no Siri permission. iOS 27's `.phone.startCall` schema stays out, because reports show Siri never calling its `perform()`.
- The controls' intent belongs to both the app and the widget extension, which Apple requires for a control that opens the app. It runs in the foreground and in the app's process (`allowedExecutionTargets = .main`). Otherwise the system may run it in the extension, and the in-memory request never reaches the app. The control may show the partner's name, because a locked phone already shows it for an incoming call.
- On a cold launch UIKit hands quick actions only to the scene's connection options ([forum 656997](https://developer.apple.com/forums/thread/656997)), so a scene delegate leaves the request.

## Ringing and connecting

- A VoIP push goes out only for a ring, never for a cancel, with no retries, because every push must report a call and a late ring is worse than none. Report the call first and call PushKit's completion only after the report returns. In iOS 27.1 PushKit runs its kill check inside that completion handler (read from the disassembly, 2026-11-15). Check again when iOS changes PushKit.
- A ring that no phone can show ends after 5 seconds as unreachable, instead of a 45 second ringback that gives false hope.
- The call connects while it rings, so sound starts about as soon as someone answers. A ringing device takes the offer and gathers candidates but sends nothing until its person answers and the server accepts. So no sound leaves a ringing phone and only the answering device connects. The partner's ringing devices learn the caller's IP address before the answer, which the developer accepted (2026-11-16). One plain peer connection answers one device. Signal needed a WebRTC fork for more, and two ringing devices that both set an answer could make the caller replay the other's DTLS handshake.
- While a call rings, connects or reconnects, both phones also poll the call row every 2 seconds. The Convex socket can sit on a network the phone left, and once the caller rang on for 18 seconds after the answer.
- A declined call reads "No answer" to the caller, the same as a ring that ran out, but the ring still stops at once. Only the person called sees "Declined call", and the data export leaves the reason out of the caller's copy. A decline on one device ends the person's other devices as "Declined on another device", not missed.
- When the partner's phone comes back with new DTLS keys, the phone that kept the call starts a new peer connection. WebRTC's own DTLS restart connected only sometimes, and never while the old connection stayed open, as after a crash (two connections in one process, 2026-11-20).
- Media goes only through TURN while the person has paused location sharing, so a person hiding where they are never gives the partner their IP address. Everyone else connects directly, because relaying everyone who doesn't share would send most calls through Cloudflare TURN, which Paeonia pays for. When Cloudflare fails, calls fall back to STUN, and only a person who must relay is refused, so a TURN outage doesn't stop all calls.

## Audio

- Nothing in the app calls `setActive` during a call. Audio started before the system activates the session gets torn down. The one exception is WebRTC's `LKRTCAudioSession`, which must hear of the system's activation (`audioSessionDidActivate`). Otherwise, after an interruption, its own count reaches zero and it deactivates the call's audio mid-call (0 kbps for 20 seconds in a test).
- Calls start on the built-in speaker and stay on AirPods, a headset or a car when one has the sound. The category is set once before the report (`playAndRecord`, `.default`, `.defaultToSpeaker`). In `voiceChat` mode iOS plays unprocessed sound much quieter, so the ringback was nearly silent. Holding a speaker call to the ear moves it to the earpiece, after the speaker blasted the developer's ear in a mall (2026-11-22).
- The engine starts once with voice and microphone together. Started for the voice alone it restarted a moment later and cut off the connected chime.
- Never use voice processing's own mute. It crashed the iPhone's audio service (2026-11-15).
- After a failed recording start, LiveKit's audio device never retries. A call answered before the microphone was allowed sent 0 kbps after Allow (2026-11-19). `CallAudio` keeps input off until the microphone is allowed and checks that it records after each change.
- The in-app ring plays through System Sound Services, so the ring/silent switch decides, and the app never touches the call's session for it.
- A cellular call ends the Paeonia call. There is no hold.
- Game sounds play inside the call's audio engine, so they reach the speaker, earpiece or AirPods at normal levels during a call. No other audio touches the session. A call that starts while a voice note or video records stops the recording and keeps the take as a draft.

## Video

- Video sends up to 1080p at 4 Mbps on every path. Until 2026-11-17 TURN calls were capped lower to save the TURN bill, and the developer chose the picture over the bill.
- The app sets no minimum video bitrate. A test build that forced 1 Mbps on a 5G upload WebRTC estimated at 300 to 700 kbps pushed the round trip to 1.4 seconds and kept dropping the call, although a speed test showed 6 Mbps (2026-11-15).
- A hot phone or Low Power Mode lowers the video, and capture too, at `serious` and again at `critical`. iOS lowers FaceTime at `serious`, and Apple asks apps to stop the camera at `critical` ([WWDC19 422](https://developer.apple.com/videos/play/wwdc2019/422/)). At `critical`, or at 20% battery unplugged, the call offers to turn the camera off.
- Each phone tells the other how big it shows their camera, and a camera shown small captures and sends about 640x480, as it does beside a shared screen (the developer's call, 2026-11-30). In a video call over Ludo both iPhones reached `serious`, and the camera's capture took 17 to 27% of a CPU core while each showed the other only as the bubble. The partner's camera is large only as the big video of the full call screen with the app in front. That holds on an iPad too, where even a narrow window shows it several times a preview's size. The bubble, a preview, Picture in Picture and the app in the background are small. A call starts large until the partner's phone says otherwise, so it starts sharp. Large applies at once and small after ten seconds, because each change restarts the camera and a quick look at another screen would restart it twice. A camera stays full size while its own person shows it as their big video, so their own picture stays sharp. A share keeps the sharer's camera small even as the partner's big video, because the screen comes first.
- Starting video lifts WebRTC's bandwidth estimate to the video's limit. A phone that sent only voice sat at 300 kbps and sent a share at 286x200 for most of a minute.
- Every camera interruption reason counts as paused, not off, because developers see iPad-only reasons on iPhones too.
- Camera frames are turned by how the phone is held. WebRTC turns them by the app's own orientation, which stays portrait on an iPhone, so a phone on its side showed the person sideways. On screen the hold is iOS's, so Portrait Orientation Lock keeps the call upright, because a person lying on their side would show sideways (the developer, 2026-11-29). When gravity holds the phone another way for a second, the full call screen shows a turn button for five seconds, as Android does when auto-rotate is off. After a tap the call and the camera follow gravity until the phone is back the way iOS has it, and the next turn asks again. The button then stays in the same place as "Turn back", so a curious tap can be undone, and undoing offers the turn again. Each tap gives the button five new seconds (the developer, 2026-11-29). Upright it ends the pill's row, level with the pill, and turned it ends the row along the top edge at the same spot, clear of the previews (the developer, 2026-11-30). In the background, where iOS stops reporting the hold, the accelerometer stands in. Core Motion delivers there while the call keeps the app awake (Apple DTS, [forum 841001](https://developer.apple.com/forums/thread/841001)).
- On a phone on its side, the partner's name, the call's length and the pill run along the edge that is the top to the person, and the previews keep out of it while anything shows there. The chevron doesn't turn, because the call still shrinks down the screen (the developer, 2026-11-30).
- A stalled video blurs after 1 second, or 3 times the recent frame gap up to 3 seconds. WebRTC's freeze counter threshold would blur every short hitch.
- A connection is weak after three bad 2-second samples and fine after five good ones, so a blip never shows. A CPU-limited encoder never counts as a weak connection. Each phone judges its own sending, because a phone can't tell its upload from the partner's download.
- LiveKit's `captureDevices()` lists only single wide lenses, so `CallCameras` finds the combined back camera itself, which lets zoom reach 0.5x.
- A phone can send both cameras, each on a camera lane of its own at up to 1.5 Mbps, so the two send less than one camera's 4 Mbps. Both run only on a cool phone that can, with no share and no sleep mode. Otherwise the main camera runs alone, and the second comes back when the block lifts. Turning both on makes the back camera main, as in FaceTime. The partner hears a camera as on from its first frame, because LiveKit reports a start that sends nothing as a success (spike, 2026-11-30).
- Both cameras follow FaceTime's split (the developer's FaceTime screenshots, measured 2026-11-30). The main camera sends a tall 3:4 picture and the other a wide 4:3 one, as the phone is held, and while the partner sends both, a phone's lone camera sends the wide 4:3 too. Both screens are then built only from whole pictures of these two shapes, and every picture a person sees of themselves is the one the other person sees. While either phone is held on its side (each tells the other with a `hold` message, which `CallHoldSensor` settles), every picture of both cameras is a square instead: the sender's main and other camera and the partner's lone camera. A turned screen shows two equal squares side by side, as large as fit, the main first, and an upright screen stacks them. The sender's other camera is a small square inset in the main one's corner, clear of the call's top buttons, and the partner's own preview is a square in a corner of the second picture. When both phones are upright again the 3:4 and 4:3 shapes come back. No picture of both cameras is cropped further. While this person sends both and the partner one, the partner's wide picture sits on top and the person's main camera below it, full width, about 61 percent of an iPhone's height, with the other camera as a small wide inset in its top corner. The flip button and the zoom slider sit in the bottom corner and bottom middle of that picture, above the call's buttons and clear of the screen's edges, as tall as the call's buttons (44 pt) and on one center line with them, so on a phone on its side the chevron, flip button and slider share one line. On a phone on its side the pictures sit side by side and the person's own go to the end away from the call's buttons. A partner who sends both shows their main camera big and tall on top and the other wide below, with the person's own wide preview in a corner of the lower picture. Turned, the main camera comes first. Pictures that don't fit shrink together and center, and the screen's background shows around them. A tap on the inset flips the cameras. The both cameras button sits above the call's buttons, beside flip while one camera runs, only while the person's own camera is the big video, and dims with the reason while a share, sleep mode or heat holds the second camera back. When both phones send both cameras, the partner's two pictures fill the screen and the person's own two show as a preview, the main one with its inset. Turning both cameras on or off spins the person's own tile about its vertical axis, as FaceTime flips it, and the arrangement changes while the tile is edge on, so it lands on a live picture. The partner's second camera opens from the line between the two pictures once its first frame has come, so the picture that opens always shows something, and closes into it. The picture that shrinks waits for the one that grows to cover its place, so the background never shows between them, and your own cameras turning away or coming round have the partner's picture behind them. Reduce Motion fades the stage instead. FaceTime itself crops: its inset is about square and the partner's strip and the wide picture about 1.22, where Paeonia keeps 4:3 whole.
- The back camera keeps its zoom for the whole call, through a flip to the front camera and back, because LiveKit's capturer resets it at every start (the developer, 2026-11-30). A tap on the person's own camera while it is the big video focuses and exposes there, as in the Camera app. The controls never hide while the person's own camera is the big video, neither on a tap nor when idle, because that is when they most likely want the zoom, the flashlight or the flip button (the developer, 2026-11-30).
- Picture in Picture runs during every call, voice too, so the person still sees where the partner is and a camera the partner turns on shows at once. It can't start once the app is in the background. It draws with `AVSampleBufferDisplayLayer`, because a Metal view stops drawing in the background. An iPhone's camera runs outside the app only while Picture in Picture runs. Release the controller when the call ends, because `stopPictureInPicture()` does nothing in the background and leaves a black window. Give each new source view a new controller, because AVKit keeps watching the first one. While the partner sends both cameras, the window shows both as one view, main camera first, placed as the call screen places them, in the tall shape of the two together. Of two source views the same size the main lane's is the source, so the window never moves from half to half.
- Presence keeps running in the background during a call so Picture in Picture can show where the partner is. The person still counts as away. Over the partner's video the words sit centered at the bottom and close after a few seconds to a picture, the place's or, while the partner is out of Paeonia, an app symbol, so the window always says where they are. The picture slides to the middle as the words fold away. Picture in Picture draws its words and badges at one set size, 180 points on the short side, and scales them to the window as it scales the video, so they look the same in every window and "På samtaleskjermen" fits on one line even in the smallest. A status too long for that, such as "Svarer på dagens spørsmål", takes the pill's short words (the developer's call, 2026-11-30).
- While the partner waits in a game where it is this person's turn, Picture in Picture says "Your turn" with the game's picture and stays open, because that is why they opened it during the call (the developer's call, 2026-11-30). Its badges keep 8 points from the edges, clear of the window's round corner, which is about 28 points on an iPhone.
- The pill under the partner's name on the call says where they are, "Here with you" while both have the call screen open or for two seconds after they meet anywhere else, and "Not in Paeonia" while they are away. In a video call it sits in the middle above the controls, under the call's notices, where no preview goes, and moves down when the controls hide, because a pill that shows everywhere else in the app must not disappear here (2026-11-27). Beside a lone flip button it sits at the button's height. Beside a fitted shared screen it sits after the previews, because above the controls it hid the bottom of the share, and shrinking the share for it wasted the room under the previews. Only where the previews leave no room, such as in a voice call, does the share make room above the controls (2026-11-29).
- The screen stays awake while a camera or a share is on, and in sleep mode. A voice call dims as usual.

## Screen sharing

- ScreenCaptureKit captures inside the app with the system's picker. There is no broadcast extension. iOS 27, Paeonia's minimum, deprecates `RPSystemBroadcastPickerView`, and the extension's 50 MB limit and frame socket go away. ScreenCaptureKit needs no entitlement on iOS. Apple's sample's `com.apple.developer.screen-recording` makes provisioning fail.
- The `screen-capture` background mode keeps a share running outside the app. Without it the stream stops with error -3824. The App Review notes must say it sends the person's screen to their partner after they pick it (guideline 2.5.4). If App Store Connect rejects it as an invalid value, as it did until August 2026, file feedback.
- The share is a third media section from the first offer, so starting or stopping never renegotiates.
- A share is turned by how the sharer holds the phone, because ScreenCaptureKit left a turned iPhone's screen unturned (2026-11-29). An app that stays portrait on a phone held sideways then shows turned. The viewer gets no button to turn it back until phone tests show such misses (the developer, 2026-11-29).
- The screen goes through a plain video source, not WebRTC's screen-sharing mode, and degrades with `maintainFramerate`. Screen-sharing mode caps the quantizer and drops frames. Paeonia's first share arrived at 1 to 5 frames a second, and the probe measured 10 direct and 4 on TURN. The screen gets priority over the camera in a share.
- The H.265 encoder's per-frame bit cap reaches LiveKit's private `_compressionSession`. It silently does nothing if LiveKit renames that field. Don't set `ExpectedFrameRate`, which made VideoToolbox drop frames.
- A still screen resends its last frame every second, so a lost frame gets repaired.
- One partner shares at a time, and a new share takes over, as in FaceTime. Share turn numbers decide races inside the relay's delay, and equal turns go to the caller.
- Sharing shows everything, nicknames included. The picker says the whole screen is shared. The shared screen also contains the partner's own video, because iOS can't exclude a window. The developer turned down showing a photo instead (2026-11-16).
- A tap on the partner's shared screen hides the controls and the person's own preview and fills the display with it. The partner's camera stays in the corner over it, as in FaceTime, so their face never leaves while they show something (2026-11-29).
- A share sends the shared apps' sound too, mixed with the microphone, and still sends it while the person is muted.
- Streaming apps probably show black. Paeonia offers no way to watch them together. A synced countdown was dropped on 2026-11-23, because Paeonia can't control another app's player, so the two drift apart. Watching together comes back only as video Paeonia plays itself.

## Inside the call

- Drawing together needs no feature, because the call keeps running while people move around the app.
- Together offers today's question, a topic, drawing, a game, a memory and "Send a heart". The heart is there for VoiceOver and Switch Control, which can't double-tap. A live topic round is a mode of Topics that exists only during a call. It is not a game kind, so it has no Games card, history or score. It skips questions that need a voice note or a photo, because the call holds the microphone. A private topic is never named to the partner.
- A round on screen is a place of its own, so the partner's pill says "Answering Travel" and a tap joins it. Today's question is a place too. The picker, the letters and every other sheet stay the tab under them, because they would give a surprise away.
- What the partner opens from Together stays on the call until this person opens it, closes it or is already there, and no later notice replaces it. A round invite is the one that asks for something, so it has Join and plays the nudge with a light tap, never in sleep mode.
- Hearts travel only on the relay. They never reach the server and don't count toward the Us tab's hearts. Haptics can't play in the background, so there a quiet heartbeat sound plays in the call's engine instead.
- Flip is a button on the person's own preview, and above the call's buttons while their own camera is the big video, because a double-tap alone went unnoticed. A double-tap flips only the big own camera, because a double-tap on a preview would delay every swap.
- Call photos are Live Photos and go into one memory per call, saved through the outbox at once so nothing is lost when the call ends. A call within an hour of the last one joins its memory, so a dropped call and its call back make one memory. The developer chose that over one memory per day, because a day mixes calls and partners in different time zones disagree on the day.
- A call photo is the call's stage as the person arranged it: which video is big, the previews' corner, and every video that shows, the partner's camera, their shared screen and the person's own camera, each at its place, shape and rounded corners, with plum around. Every photo has one shape, 9:16 held upright and 16:9 on its side, so the memory's photos all match. A partner's camera held the other way shows whole with plum around it. A video of two cameras shows as it does on screen, its two pictures or its inset each whole in its shape, and the Live clip follows the same places. The shutter shows whenever a video shows, and full screen mode hides it (the developer's choice, 2026-11-30).
- A call photo's clip has the call's sound, both voices, as the developer asked (2026-11-26), and a shared screen's sound as the partner hears it. A muted microphone records silence. As in the Photos app, the play as a photo scrolls into view is silent, and a hold, the Live badge or VoiceOver plays it with sound. Photos taken before the change stay silent, because their sound was never kept.
- A call photo, and a screenshot taken while the partner's shared screen shows, tell the partner. Their call says so, and Picture in Picture flashes white and shows a badge in its top corner while the notice lasts, a shutter button for a photo and a viewfinder for a screenshot (the developer's choice, 2026-11-29).

## Sleep mode

- Sleep mode is for a couple who fall asleep on a call. It belongs to the call, so either partner's tap changes it for both. Higher version wins, and equal versions go to the caller. Each phone's own rest is separate state that only that phone sets.
- A camera stays as its person left it, because some people want it on while they sleep (the developer, 2026-11-22).
- The screen stays on with a dim moving clock, because people turn on the mode to keep each other on screen. The app never changes `UIScreen.brightness`, because that outlives the app until the phone locks.
- A call in sleep mode ends silently, however it ends. Only an end nobody tapped for is marked "ended while you slept". The server's own ends write a plain row, because they can't know the mode.
- The timer travels as seconds left, not a time. A phone with a slow clock ended the call early for both.
- Voice Isolation stays off in sleep mode, because it would probably cut the breathing a partner wants to hear.

## After a call

- A missed call sends a push under the Messages switch with "Send a message". A completed call writes a quiet row that never marks the chat unread, and grows into a card when it left photos, games or a question.
- A decline's reply is an outbox operation whose id is the reply's message id, so a retry writes nothing twice. One mutation ends the ring, writes the missed row and writes the reply 1 ms later as a reply to that row. LiveCommunicationKit has no reply action (iOS 27.3 SDK), so a decline on the Lock Screen posts a local "Reply to Robin?" notification.
- A call of a minute or more counts toward the streak, checked one minute after the answer and again each new couple day. Waiting for the end would miss calls that cross midnight.
- Every call sends a quality report whatever the person chose about usage statistics (the developer, 2026-11-16), so call quality can be read without the dashboard. It holds no content, location or device id, and it is deleted after 30 days or when the couple ends. The privacy policy describes it. Each video stream, a camera on either lane or the screen, has its own record by role, so a camera left on the second lane counts like one on the first.

## Knowing when to call

- "Ask to talk" rings nobody. Answers are Now, In 10 min and Tonight. A reminder is a time-sensitive alert with a Call button, not a VoIP ring, because a VoIP push must report a call that a person's phone starts.
- Planned calls get their own table, because countdowns are date-only and remind at 09:00. A reminder sends only while the plan still has that time, so a moved or deleted plan stays silent. Its sound stays on at night because the couple picked the time. A local time that doesn't exist on a clock-change day moves to the next minute, unlike the streak clock.
- Busy comes by hand or from a Focus filter. `INFocusStatusCenter` is left out, because it is one Bool, needs a prompt and goes stale in the background. The Focus filter runs with little time and maybe no network, so it saves to the App Group first, and the newest phone time wins on the server.

## Call states

Server and phones must agree on these:

| Event | Rule |
| --- | --- |
| Start while the partner's call rings | `start_call` answers it. Mutations run one at a time, so no tie-break. |
| Start with an ended call's id | Refused, so a late retry never takes over a newer call. |
| Start while a call runs | The call moves to that device and raises `devices_version`. Phones drop messages with an older version. |
| Answer | First device wins. A device sends its answer only after the server accepted it. |
| Decline, cancel, timeout | Each checks the call still rings, so exactly one writes the missed row. A cancel within 5 seconds sends no missed-call push. |
| Ring timeout | 45 seconds. |
| Lost phone | Heartbeat every 15 seconds. The server ends a call after 75 seconds without one, and the other phone after 60 without a connection. |
| Long call | Ends 12 hours after the answer, longer than a night. TURN credentials last as long. |
| App swiped away | Hangs up and waits up to 4 seconds. A crash or install ends like a lost phone. |
| Answer before the microphone is allowed | The answer goes through, because iOS can't ask on a locked screen. Refusing ends the call. |
| Answer before first unlock | Fails, because the sign-in token can't be read yet. |

## Testing

The simulator has no system call UI and gets no VoIP pushes. Two simulators on a local backend cover start, answer, decline, end, the messages reaching "Just us" and sleep mode. Recents, Siri, the Lock Screen, AirPods, network changes, screen sharing and anything with two devices of one person need the phones. `log show --predicate 'subsystem == "no.paeonia.app" AND category == "CallStart"'` traces a start from outside the app. `CallStats` and `CallAudio` hold the media and audio logs.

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
- Voice and video messages right after an unanswered call, and "Reply to Robin?" after a Lock Screen decline.
- A share with banners, a password field and Netflix on screen.
- A turned phone with the camera on and during a share, in the app and in another app, with Portrait Orientation Lock on and off.
- Sleep mode overnight: screen, silence, timer, power, level thresholds, an alarm, and a night with cameras on.
- Tap to focus on the person's own big camera, front and back, held upright and turned, landing where the tap was. The back camera's zoom after a flip to the front and back, and after a swap between preview and big video.
- Both cameras: on and off, a flip of the main camera, heat and a share narrowing them to one and back, the partner's screens following the main lane, and the power a paused second camera costs. The tall and wide shapes as the phone turns, a lone camera turning wide while the partner sends both, and a tap to focus landing through the crop.
- Both cameras in Picture in Picture and in a call photo: the window's shape and its source while the partner swaps their main camera, and the photo's pictures, inset and Live clip against the screen, upright and turned.
- "Your turn" in Picture in Picture, from the partner's move to the window, with the app in the background, and the badges clear of the corner at the smallest window.
- A camera the partner shows small: 640x480 while they play with the bubble or watch Picture in Picture, 1080p again as they open the full call screen and how long it takes to look sharp, and no restart for a look away shorter than ten seconds.

## Open questions

- How loud an alarm is during a sleeping call, and whether the microphone records again within 2 seconds. If the alarm is too quiet, the timer's default becomes a time.
- Whether the partner hears game sounds through the echo canceller.
- Whether score, call, chat and "•••" fit every game toolbar on the smallest iPhone.
- Whether notification banners show in a shared screen.
- Whether ScreenCaptureKit ever marks a turned phone's frames with `SCStreamFrameInfo.videoOrientation`. `CallStats` logs what it marks.
- How a video call turns on the foldable iPhone Duo. The simulator turns the whole call a quarter turn. A council on 2026-11-18 chose to change nothing until a real Duo shows it. The candidate fix is `AVCaptureDevice.RotationCoordinator`'s angles. `CallCameras` also doesn't know the Duo's inner and outer ultra wide camera types (iOS 27.1).
