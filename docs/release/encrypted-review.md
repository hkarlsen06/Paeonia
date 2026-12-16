# Reviewing the encrypted candidate

Private rehearsal for a later build. Leave the pending submission, its notes, demo accounts and access codes alone. Neither a saved password nor an invite can unlock an existing couple’s encrypted history.

## One reviewer, one iPhone

Use a [dedicated automated partner](../../scripts/review-partner/README.md) on depressed-louis. Alex signs the ordinary private invitation agreement. The reviewer controls a fresh test inbox, opens the invitation, signs in once and confirms joining. The Mac can be offline. The [review rehearsal](app-review-recording.md) times access to the first sample. For purchases, the reviewer signs in with an unpaired buyer address that receives codes in the same inbox.

The invitation belongs to one reviewer account and one installation. Prepare fresh pairs for a second reviewer, a reinstall without keys or a repeat review. If automated access fails, resolve it before submitting. Never recover another reviewer's history for a new reviewer.

## Internal account-switching exercise

Use two fresh, isolated test identities the reviewer controls. Confirm the sign-in method can switch accounts on that phone, both have working access for the full review and neither depends on a code sent to the developer. No real partner, existing private records, seeded plaintext or bypass of encryption checks. Prove this on the release configuration before providing instructions.

1. Sign in as the first person. Turn on encryption, create an invitation, keep the six-character code briefly and sign out.
2. Sign in as the second person. Turn on encryption and enter that short code. Continue to **Show my code**. Keep the whole **partner verification** code displayed on this phone, then sign out.
3. Return as the first person. Keep this person's displayed code and enter the second person’s code. Confirm that sharing waits for the second check. Sign out.
4. Return as the second person. Enter the first person’s code. Confirm the pair is ready. Discard both codes. Post a note and a sample photo and answer today’s question.
5. Switch back. Check that the note and photo open, and that the answer appears only once both people have answered. Check the device and recovery information in You. Send a chat message and read it after switching again.

One reviewer can compare both codes this way because they control both test identities. Real couples compare directly in person or over a familiar independent channel. A device or history request uses a separate, private approval code. Never put one in review notes, logs or a support ticket.

This exercise covers account switching. It cannot demonstrate two-device scanning, iCloud delivery, push delivery or live calls. Record those results separately on two physical devices. A fresh reviewer on a different phone needs fresh accounts or an actual authorized recovery path.

## Checks with separate devices

Use disposable accounts and synthetic content. Give each partner a separate Apple Account. A spare installation on the first partner’s Apple Account lets you check iCloud delivery and call handoff. Use fresh identities for independent recovery checks so a previous success cannot unlock the next one.

| Check | Evidence to record |
| --- | --- |
| Private invitation | Send a fresh invitation using the usual messaging app. Check each supported messaging app. Tap it with Paeonia closed and open, then paste the whole message. Repeat after installing from the separate App Store link. A truncated invitation must offer a new invite or explicit code entry. The recipient must still approve joining. Expect both phones to connect without a code and to offer a comparison in Settings. Check the share preview, delivery, app link handling and the absence of the private link in logs. |
| Code fallback | Connect with only the six characters. Ask each person to find the encryption settings and explain who can read a message. Have them scan both ways, then use manual entry without the camera. Scanning alone, a mismatch and entering one’s own code must leave sharing closed. Check both languages with VoiceOver and large text. |
| iCloud Keychain alone | With the original phone offline, open a known private item on the spare without approval. Repeat with delayed Keychain delivery. A local “saved” status is insufficient evidence. |
| Existing device alone | Use an installation without the account’s synchronized key. Check that login alone and a declined request leave it locked. Approve its new code on the original phone. Check both a private item and shared history. |
| Partner alone | No personal key or existing device. Approve on the partner’s phone. A previously shared message should open. A private draft and an unreleased letter must stay unavailable. With no approvals, starting over must leave the old content inaccessible. |
| Reinstall | At the device limit, review what changes before confirming removal. Check that the save choice comes before any partner wait. Choose Later, reopen Paeonia and find the action again in You. Interrupt the save, then retry and check that it asks again. A local save must never claim delivery. |
| Lost device | Before confirming, ask which installations will lose access and which copies can remain. Remove the other Paeonia devices while the test phone is still on the Apple Account. Choose Later. Recheck codes and send a new message. Reconnect the removed phone. It must neither receive the new message nor send old queued work. Reopen Encryption & devices and cancel the iCloud confirmation. Verify the replacement key stays local. On a secure test account, explicitly save the key and test recovery on a spare. |
| System delivery | Check a locked phone, a reboot before first unlock and a background refresh. Inspect notifications, widgets and call UI for unintended names and content. Repeat after signing out and switching accounts. Test the [call paths](../features/calling.md) across networks. |

Record the build, OS versions, connectivity, outcome and any assistance each person needed. Keep codes, keys, account identifiers and content out of the record.

## Release decision

The [Keychain rehearsal](../../ios/PaeoniaAppTests/Encryption/RealKeychainJourneyTests.swift) uses real local Keychain APIs and a simulated directory. The [single-installation rehearsal](../../ios/PaeoniaAppTests/Encryption/EncryptedReviewJourneyTests.swift) uses the app gateways and a disposable local Convex deployment. It supplies test logins and a subscription grant. It exercises both identities, mutual verification, profiles, a note, photos, local search, daily answers and chat. With the [private invitation variant](../../ios/PaeoniaAppTests/Encryption/EncryptedReviewJourneyTests+PrivateInvite.swift), two isolated accounts run on the same simulator. It checks the entire invitation from the message text through the signed agreement. It cannot confirm what a messaging app or the OS delivers. Both tests end the disposable relationship by reporting one selected message. Keep this last step out of instructions for a reviewer using live accounts.

Rehearse the reviewer instructions from a clean install of the [signed candidate](encryption-record.md). Record whether a reviewer can sign in and access paid features without help. Check account switching separately. The local checks bypass those steps and cannot establish that the instructions work in a distribution build.

[Apple’s review guidelines](https://developer.apple.com/app-store/review/guidelines/#app-completeness) require working access and any resources needed for review. A fully featured demonstration mode for security or legal reasons requires prior approval. The local encryption illustration and developer scenarios are insufficient. If account switching or reviewer access fails, resolve it before submission.

Reassess [export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) against the actual binary, including CryptoKit, protocol code and bundled WebRTC. Record the determination and any required [documentation](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation/) before uploading to TestFlight or App Review. The encrypted candidate leaves the old exemption answer out of the app’s property list. Answer Apple’s questions for this binary. No determination or Apple approval is implied here.
