# App Review recording and rehearsal

Use this for the next [encrypted candidate](encrypted-review.md). Leave build 20261207.2259, its attachment, notes and review accounts alone. The packet tool works offline and cannot submit anything.

## Record two phones

Install the same signed candidate on two physical phones. Use disposable accounts, separate Apple Accounts and sample content. Keep the accounts reserved for Apple out of the recording and rehearsal. Check that prices load and the buyer has no active sandbox subscription. Have an older test pair ready with a broken streak still eligible for restore.

Start on the Home Screen. Show both phones when the other person's action matters. If screen recording conflicts with sharing the screen, film the phones with a separate camera. Hide banners and obscure inboxes, invitations, codes, faces, addresses and precise locations. Check the sound and the frames between cuts too.

| Chapter | Show in order |
| --- | --- |
| launch | Open Paeonia. Choose "I'm inviting", make a drawing, sign in and set up encryption and a profile. Show the widget and notification prompts. |
| purchase | Hold on the prices, renewal terms and restore option. Subscribe in the sandbox. |
| pairing | Send a private invitation. On the second phone, open it, sign in, turn on encryption and confirm joining. Show both phones ready with one subscription. |
| sharing | Reveal today's answers, receive a drawing on the Home Screen, send a chat, play Four in a Row and add a memory. |
| restore | Switch to the eligible test pair. Open the streak on Us, show the deadline and buy a restore in the sandbox. Return to the original pair. |
| location | Open the map on Us. Show the separate choices for location while open and while closed. Pause sharing. |
| call | Start a video call. Show the microphone and camera prompts. Answer on the other phone and open Together. |
| screen | Choose screen sharing. Show the Home Screen on the receiving phone, then stop sharing and end the call. |
| safety | Show the build in You, then Encryption & devices. Open Privacy and safety > Report and leave. Show evidence selection and blocking. Stop before confirming. |
| deletion | Open You > Your profile > Delete account. Complete deletion on the disposable account. |

Export the final cut as `review.mp4`. Check every chapter on that file. Replace the recording if the flow changes.

## Prepare the notes

Keep the video and [verified distribution record](encryption-record.md) in the same private directory outside the checkout. Set `CASE` to that directory. Use Node and `ffprobe` from the repository root.

```sh
umask 077
node scripts/review-packet.mjs --template > "$CASE/review.json"
```

Fill in the build number, each tested device model and numeric OS version. Confirm the regional and service details against the [notes](../../ios/app-store/encrypted-review-notes.txt). If a claim differs, correct the notes first. Enter chapter start times as `MM:SS` beginning at `00:00`. Keep credentials, private invitations and codes out of the form.

```sh
node scripts/review-packet.mjs --draft "$CASE" > "$CASE/draft.txt"
```

## Rehearse without help

Give someone unfamiliar with this build a clean installation on one iPhone and only what Apple will get. Use two spare inboxes for rehearsal, each with its own [private invitation and partner](../../scripts/review-partner/README.md). Give them the video and the draft starting at "Start on one iPhone". Supply the primary inbox credentials separately and append the inbox details described below to their copy. Reserve fresh accounts and invitations for Apple.

1. Start timing when they begin opening the first inbox. Stop when they can see the first sample in Paeonia. Include email delivery and setup. Record `secondsToFirstSample` and any point where they needed help.
2. Confirm one Paeonia sign-in opens paid features without a purchase or manual code comparison. Check the drawing and memory. Ask about the game in Chats > Just us. Reply “Yes please” to the offer of a hint. Check the suggested column and play a turn in Games > Four in a Row. Expect Alex to respond to your move.
3. Have them switch to the second inbox and follow its invitation. Use a dedicated buyer whose monthly sandbox subscription has expired. Check that the buyer can start over with a new key, join and subscribe without help and that both partners then have access.
4. Have them find each feature in the MP4 using only the timestamps. Confirm each shows the stated action and exposes no private data.

Fix any step that takes help or keeps someone waiting a minute for the first sample. Repeat with fresh accounts. Copy the successful draft's `packetSHA256` into `review.json` and mark only checks that passed. The digest ties the rehearsal to the app, notes and video. The tool checks the supplied record and results. It cannot verify a person's experience or the contents of the video.

Alex uses the regular presence settings and replies for up to 24 hours after pairing. Only the first pair gets automated replies. Verify the avatar appears when both accounts share presence and disappears when the reviewer turns it off. Show calls and screen sharing with two phones in the recording. Alex cannot answer calls.

## Prepare App Review Information

Verify independent access to both mailboxes and a working partner for each invitation. [Apple asks for a demo account with an expired subscription](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/). Mark `expiredSandboxSubscription` only after checking the reserved buyer’s expired sandbox transaction. An expired partner grant alone cannot satisfy this check. Replace unused invitations before they expire. Check this throughout review. The reviewer must be able to retrieve every sign-in code without contacting us.

- Use Sign-in required for the main review inbox address and password. Provide access only to an isolated test mailbox.
- Append the webmail address for the review inbox and the purchase inbox's webmail address, username and password privately in Notes. Record only the number of UTF-8 bytes this will add, including line breaks, in `privateDetailsBytes`.
- Run the final check. Use the output only on success. It leaves out the private details.

```sh
node scripts/review-packet.mjs "$CASE" > "$CASE/notes.txt"
```

On an authorized submission, add the private details, check the final 4,000-byte limit and attach the exact MP4. If Apple [only asks for information](https://developer.apple.com/help/app-review/after-submitting-for-review/review-status/), reply in App Store Connect without resubmitting.
