# App Review screen recording

A script for the recording sent with the 1.0 submission. Apple often asks new developers for one under guideline 2.1. Their request usually asks for a recording on a physical iPhone that starts at launch and shows the typical flow: sign-up, sign-in, paid content, user content, permission prompts, reporting and account deletion.

The recording also shows what a reviewer cannot test alone: a call and the drawing widget between two paired phones. The review notes (`ios/Scripts/app-review-notes.txt`) say these need two accounts on two devices.

Phone A records. Phone B is the partner and stays off camera.

## Before recording

### The build

- Install the exact build you submit, from TestFlight, on both phones. An Xcode build shows a different build number in the You tab.
- Write down the build number from App Store Connect, to match it against the You tab's footer.
- Deploy the backend that build expects.
- The in-app purchases must be set up in App Store Connect, or the paywall loads no prices. Open the paywall once on a spare account to check.
- Phone A's Apple ID must have no Paeonia subscription still running from earlier TestFlight testing, so the paywall shows a new purchase.

### Permission prompts

iOS shows a permission prompt only while the app has never been answered. Turning a permission off in iOS Settings does not bring the prompt back. It sets the answer to Never, and the app then shows its own "Choose in Settings" state instead.

To bring every prompt back:

1. Delete Paeonia from both phones. This also removes its widgets.
2. Install it again from TestFlight.
3. If a prompt still does not show, for example notifications, go to Settings > General > Transfer or Reset iPhone > Reset > Reset Location & Privacy. This resets every app on the phone.

The prompts this recording shows, and what triggers each one:

| Prompt | When it shows |
|---|---|
| Notifications | During setup, at question time or on the invite screen |
| Location While Using | Turning on sharing from the map card on Us |
| Location Always | Saying yes to sharing while Paeonia is closed, right after |
| Microphone | Starting the first call |
| Camera | Starting the first video call |
| Local network | During a call when both phones are on the same Wi-Fi |
| Contacts | After the first call ends, through the "Show [partner] on calls" sheet |
| Siri | After the second call ends, about 2.5 seconds later |
| Face ID | Turning on App lock (optional) |

### The phones

- Use fresh accounts on both phones. Sign in with Apple on A, so the recording shows it, and an email code on B.
- Put both phones on the same Wi-Fi.
- Set Auto-Lock to Never on A (Settings > Display & Brightness). Screen recording stops when the phone locks.
- Turn on a Focus on A that only lets Paeonia through, so other apps' banners stay out of the video.
- Set A's language to English and charge both phones.
- Put Screen Recording in Control Center on A. Sound is not needed.
- The map shows both phones' real locations. Record somewhere you are fine showing to Apple.
- Do one full dry run, then delete and install again for the real take.

## The recording

Start recording on A's Home Screen.

### 1. Launch and sign up (A)

1. Tap the Paeonia icon.
2. Welcome: tap "I'm inviting". Pick a start date and make the first drawing.
3. Sign in with Apple and set up the profile.
4. Setup steps: add the drawing widget to the Home Screen when asked, then answer the first question. Allow notifications when iOS asks.

### 2. Subscribe (A)

1. The paywall shows. Pause on it so the price, period and terms can be read.
2. Subscribe. TestFlight purchases cost nothing.
3. The invite screen shows the code.

### 3. Pair

1. On B, off camera: tap "I was invited", enter the code, sign in and finish setup.
2. A shows the pairing celebration, then Us.

### 4. The daily question

1. On B, answer today's question.
2. On A, open the reveal and show both answers.

### 5. The drawing widget

1. On B, draw something and send it.
2. On A, go to the Home Screen and show the widget with B's drawing.
3. Tap the widget. It opens the drawing.
4. Draw on it and send it back. Live drawing shows if B has the drawing open at the same time.

### 6. Location

1. On A, Us: turn on sharing from the map card. Allow While Using when iOS asks.
2. Say yes to sharing while Paeonia is closed. Choose Always when iOS asks.
3. On B, off camera: turn on sharing too, so the map and distance show on A.

### 7. Call

1. On A, Us: tap the phone button, then Video call. Allow the microphone and camera.
2. On B: answer.
3. On A: show the call controls and open Together, then share the screen for a few seconds. Apple checks why Paeonia keeps sharing the screen outside the app (guideline 2.5.4), and this shows what it is for.
4. If iOS asks about the local network, allow it.
5. Hang up. The "Show [partner] on calls" sheet shows. Add the partner and allow Contacts.
6. Optional: call again and hang up to show the Siri question.

### 8. The rest of the app (A)

Keep each one short.

1. Chats: send a message in Just us.
2. Games: play a few moves of Four in a Row with B.
3. Memories: add one memory.

### 9. You (A)

1. Open the You tab and scroll to the bottom. The footer reads "Version 1.0.0 (build)". Hold on it for 2 seconds.
2. Open Subscription to show the active plan.
3. Open Privacy and safety and show Report and leave. Either confirm it, which ends the couple, or stop at the last confirmation.
4. Go to You > Your profile > Delete account and delete the account.

Stop recording.

## After recording

- Trim the end, but keep the Home Screen at the start.
- Export as MP4 and keep the file small enough to upload. Compress it rather than sending a link.
- In App Store Connect, attach the video under App Review Information and paste the review notes printed by `bun run review-codes:mint`.
- If Apple asks for the recording after submission, reply to the request with the same file and answers, then press Resubmit.
- Record again if a screen in the script changes before submission.
