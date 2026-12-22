# App Review recording

One recording serves every version. [`review.json`](../../ios/app-store/review.json) holds the version it shows, its size, MD5 and chapter times. The file itself is `review.mp4` in `~/.local/share/paeonia-release/review/`, outside Git.

Each version's `sinceVideo` in `review.json` tells Apple what looks different now. An empty string says nothing does. To write it, compare `git log v<recorded version>..HEAD -- ios/` with the table below, and describe every difference since the recording, not only this version's. Record again when a feature in the table works differently, such as a new purchase or a new way to join a partner. A moved button or a new look needs only the sentence.

## Record two phones

Install the same TestFlight build on two physical phones. Use disposable accounts, separate Apple Accounts and sample content, never the accounts reserved for Apple. Check that prices load and the buyer has no active sandbox subscription. Have an older test pair ready with a broken streak still eligible for restore.

Start on the Home Screen. Show both phones when the other person's action matters. If screen recording conflicts with sharing the screen, film the phones with a separate camera. Hide banners and obscure inboxes, invitations, codes, faces, addresses and precise locations. Check the sound and the frames between cuts too.

| Chapter | Show in order |
| --- | --- |
| Launch | Open Paeonia. Choose "I'm inviting", make a drawing, sign in and set up encryption and a profile. Show the widget and notification prompts. |
| Purchase | Hold on the prices, renewal terms and restore option. Subscribe in the sandbox. |
| Pairing | Send a private invitation. On the second phone, open it, sign in, turn on encryption and confirm joining. Show both phones ready with one subscription. |
| Sharing | Reveal today's answers, receive a drawing on the Home Screen, send a chat, play Four in a Row and add a memory. |
| Streak restore | Switch to the eligible test pair. Open the streak on Us, show the deadline and buy a restore in the sandbox. Return to the original pair. |
| Location | Open the map on Us. Show the separate choices for location while open and while closed. Pause sharing. |
| Video call | Start a video call. Show the microphone and camera prompts. Answer on the other phone and open Together. |
| Screen sharing | Choose screen sharing. Show the Home Screen on the receiving phone, then stop sharing and end the call. |
| Safety | Show the build in You, then Encryption & devices. Open Privacy and safety > Report and leave. Show evidence selection and blocking. Stop before confirming. |
| Deletion | Open You > Your profile > Delete account. Complete deletion on the disposable account. |

End the video with the build, tested devices and OS versions. Confirm that features are the same across regions. List the core services and what they do on screen. Check Clerk for sign-in, StoreKit for purchases, Cloudflare for the drawing and call relays, OpenFreeMap and Apple Maps for maps, and PostHog for opt-in analytics. Explain that only the review partner uses a local model to select replies.

Replace `review.mp4` with the final cut, and update `video` in `review.json` with `stat -f %z` and `md5 -q`. List only the chapters Alex cannot demonstrate, which are streak restore, calls and screen sharing. Check each time against the file.

## Rehearse on one phone

Do this when sign-in, joining a partner, encryption setup, the subscription screen or Alex changed. Run `scripts/review-partner/setup --name rehearsal-2 --apply`, which never touches Apple's accounts. Give someone new to Paeonia, or a fresh agent, a clean install, the notes from `bun run app-store review` and the logins in `access-rehearsal-2.json`.

1. Time the first sample from opening webmail, including email delivery. It should open in under five minutes, with no single wait over a minute and no help.
2. Check that they can join Alex with one sign-in and set up encryption without a profile photo, purchase or code comparison. Let them find the drawing, memory and chat, ask for a hint and play a turn in Four in a Row. Check that the avatar disappears when they turn off presence.
3. Have them sign out and sign in as the buyer. The code should arrive in the same inbox, and they should reach the subscription screen and subscribe in the sandbox without another invitation.

Fix the step that stopped them and repeat with a new set. Remove it with `--end --apply`.

## When the review command stops

`bun run app-store review` checks the attached build, manual release, the notes, the login, the recording and Alex. With `--apply` it uploads and reads everything back from App Store Connect, and `--submit` checks Alex once more first. It reuses a matching video and never deletes attachments, so resolve a different one in App Store Connect. After a failed write, check the submission status and run the plan again.

It submits only the app version. A new in-app purchase must join the draft first, and then `asc review submissions-submit` sends both.

If the reviewer used up the invitation or needs a clean start, run `scripts/review-partner/setup --replace --apply`. The addresses and password stay the same. If Apple [only asks for information](https://developer.apple.com/help/app-review/after-submitting-for-review/review-status/), reply in App Store Connect without resubmitting.
