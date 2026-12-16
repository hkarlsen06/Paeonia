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

End the video with the build, tested devices and OS versions. Confirm that features are the same across regions. List the core services and what they do on screen. Check Clerk for sign-in, StoreKit for purchases, Cloudflare for the drawing and call relays, OpenFreeMap and Apple Maps for maps, and PostHog for opt-in analytics. Explain that only the review partner uses a local model to select replies.

Export the final cut as `review.mp4`. Check each chapter on that file. Only streak restore, the call and screen sharing appear in the notes. Replace the recording if the flow changes.

## Prepare the notes

Keep the video and [verified distribution record](encryption-record.md) in the same private directory outside the checkout. Set `CASE` to that directory. Use Node and `ffprobe` from the repository root.

```sh
umask 077
node scripts/review-packet.mjs --template > "$CASE/review.json"
```

Fill in the build number, each tested device model and numeric OS version. Check the regions, services and devices shown at the end of the video against the build. Enter chapter start times as `MM:SS` beginning at `00:00`. Keep credentials, private invitations and codes out of the form.

```sh
node scripts/review-packet.mjs --draft "$CASE" > "$CASE/draft.txt"
```

## Rehearse without help

Give someone new to Paeonia a clean install on one iPhone. Use a spare [review setup](../../scripts/review-partner/README.md). Give them the [notes](../../ios/app-store/encrypted-review-notes.txt) from the draft without its first two lines, the video and the same private details Apple will get. Reserve fresh accounts for Apple.

1. Time the first sample, starting when they open webmail. Include email delivery. Record `secondsToFirstSample` and any help they needed.
2. Check that they can join Alex with one sign-in. They should set up encryption without needing a profile photo, purchase or code comparison. Let them find the drawing, memory and chat, ask for a hint and play a turn in Four in a Row. Check that the avatar disappears when they turn off presence.
3. Have them sign out and use Sign in with the unpaired buyer. Confirm the code arrives in the same inbox. They should reach the paywall and subscribe in the sandbox without another invitation. Only the disposable buyer can use Start over.
4. Check the timestamps against the video. Confirm that the recording covers calls, screen sharing and streak restore, which Alex cannot demonstrate.

If the first sample takes a minute or someone needs coaching, fix the step that stopped them. Repeat with fresh accounts. Copy the successful draft's `packetSHA256` into `review.json` and mark only checks that passed. The tool checks the record and reported results. It cannot verify the footage or a person's experience.

## Prepare App Review Information

Verify both email addresses reach one isolated inbox and sign in to different Paeonia accounts. Put only Alex's invitation in the inbox before the review. Replace unused invitations before they expire. Check the partner and inbox throughout review.

[Apple asks for a demo account with an expired subscription](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/). Mark `expiredSandboxSubscription` only after checking the reserved buyer's expired sandbox transaction.

- Put the primary email address and webmail password in Sign-in Information.
- Add the webmail URL and the purchase account's email address privately in Notes. Keep the invitation, sign-in codes and credentials out of the checkout. Record only the extra UTF-8 bytes, including line breaks, in `privateDetailsBytes`.
- Run the final check. Use the output only on success. It leaves out the private details.

```sh
node scripts/review-packet.mjs "$CASE" > "$CASE/notes.txt"
```

On an authorized submission, add the private details, check the final 4,000-byte limit and attach the exact MP4. If Apple [only asks for information](https://developer.apple.com/help/app-review/after-submitting-for-review/review-status/), reply in App Store Connect without resubmitting.
