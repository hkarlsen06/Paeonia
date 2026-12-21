# Reviewing the encrypted candidate

Private rehearsal for the encrypted candidate. Neither a saved password nor an invite can unlock an existing couple’s encrypted history.

## One reviewer, one iPhone

Use a [dedicated automated partner](../../scripts/review-partner/README.md) on depressed-louis. Alex signs the ordinary private invitation agreement. The reviewer controls a fresh test inbox, opens the invitation, signs in once and confirms joining. The Mac can be offline. The [review rehearsal](app-review-recording.md) times access to the first sample. For purchases, the reviewer signs in with an unpaired buyer address that receives codes in the same inbox.

The invitation belongs to one reviewer account and one installation. Prepare fresh pairs for a second reviewer, a reinstall without keys or a repeat review. If automated access fails, resolve it before submitting. Never recover another reviewer's history for a new reviewer.

## Internal account-switching exercise

Use two fresh, isolated test identities the reviewer controls. Confirm the sign-in method can switch accounts on that phone, both have working access for the full review and neither depends on a code sent to the developer. No real partner, existing private records, seeded plaintext or bypass of encryption checks. Prove this on the release configuration before providing instructions.

1. Sign in as the first person. Turn on encryption, create an invitation, keep both groups of six characters briefly and sign out.
2. Sign in as the second person. Turn on encryption and join with both groups. The first sign-out erased the inviting key for this check. After the celebration, open the help on the waiting screen and choose **Compare on a call**. Write all 16 groups on paper, go back and sign out.
3. Return as the first person and choose **Compare on a call**. Check every group against the paper. Stop if any differ. Tap **Every group matches** and verify sharing still waits for the second check. Sign out.
4. Return as the second person and choose **Compare on a call**. Check all 16 groups again before tapping **Every group matches**. Destroy the paper. Confirm the pair is ready. Post a note and a sample photo and answer today’s question.
5. Switch back. Check that the note and photo open, and that the answer appears only once both people have answered. Check the device and recovery information in You. Send a chat message and read it after switching again.

This works only because the reviewer controls both test identities. Real couples check in person or call a number they know outside Paeonia. Never send a screenshot. A device or history request uses a separate, private approval code. Keep all codes out of review notes, logs and support tickets.

This exercise covers account switching. It cannot demonstrate two-device scanning, iCloud delivery, push delivery or live calls. Record those results separately on two physical devices. A fresh reviewer on a different phone needs fresh accounts or an actual authorized recovery path.

## Checks with separate devices

Use disposable accounts and synthetic content. Give each partner a separate Apple Account. A spare installation on the first partner’s Apple Account lets you check iCloud delivery and call handoff. Use fresh identities for independent recovery checks so a previous success cannot unlock the next one.

| Check | Evidence to record |
| --- | --- |
| Private invitation | Send a fresh invitation using the usual messaging app. Check each supported messaging app. Tap it with Paeonia closed and open, then paste the whole message. Repeat after installing from the separate App Store link. A truncated invitation must offer a new invite or explicit code entry. The recipient must still approve joining. Expect both phones to connect without a code and to offer a comparison in Settings. Check the share preview, delivery, app link handling and the absence of the private link in logs. |
| Invitation QR | Show the QR on one device. On the other, allow the camera once, scan in Paeonia, and stop before joining. Test from Welcome, the subscription screen and an existing invitation. The normal Join action and the celebration should lead to automatic verification. Try an expired invitation and a denied camera separately. |
| Two-group invite | Enter the whole code from one device, wait for the preview and tap Join. Check automatic verification after the celebration with no follow-up comparison. Repeat with a typo in the second group. Sharing must wait for a direct check. On a second installation expect its own code. |
| Choosing together | With both check screens open, choose a call on one. The other should see the matching read or listen step. Try showing and scanning separately. Neither camera may start remotely. A method change must leave any pending confirmation alone. |
| Older six-character invite | Check the heart and celebration come before the partner check. No profiles or shared content should appear yet. The inviter scans the live QR code on the other phone and confirms. The person who joined must see **Codes match** on the inviter's phone and confirm on their own. Verify that neither the scan nor the first confirmation opens sharing. |
| Interrupted scan | Interrupt after the first confirmation. The waiting phone can show a fresh QR code or the shared code. Only the other person needs to check and confirm. An expired or unrelated QR code must fail. |
| Call without a camera | With a fresh pair, call a known number outside Paeonia. The person who joined reads all 16 groups aloud. Check that a mismatch leaves sharing closed. When every group matches, the inviter confirms first, then the reader. Test both methods in both languages with VoiceOver and large text. Ask each person to find the local recheck in Settings and explain who can read a message. |
| iCloud Keychain alone | With the original phone offline, open a known private item on the spare without approval. Repeat with delayed Keychain delivery. A local “saved” status is insufficient evidence. |
| Existing device alone | Use an installation without the account’s synchronized key. Check that login alone and a declined request leave it locked. Approve its new code on the original phone. Check both a private item and shared history. |
| Partner alone | No personal key or existing device. Approve on the partner’s phone. A previously shared message should open. A private draft and an unreleased letter must stay unavailable. With no approvals, starting over must leave the old content inaccessible. |
| Reinstall | At the device limit, review what changes before confirming removal. Check that the save choice comes before any partner wait. Choose Later, reopen Paeonia and find the action again in You. Interrupt the save, then retry and check that it asks again. A local save must never claim delivery. |
| Lost device | Before confirming, ask which installations will lose access and which copies can remain. Remove the other Paeonia devices while the test phone is still on the Apple Account. Choose Later. Recheck codes and send a new message. Reconnect the removed phone. It must neither receive the new message nor send old queued work. Reopen Encryption & devices and cancel the iCloud confirmation. Verify the replacement key stays local. On a secure test account, explicitly save the key and test recovery on a spare. |
| System delivery | Check a locked phone, a reboot before first unlock and a background refresh. Inspect notifications, widgets and call UI for unintended names and content. Repeat after signing out and switching accounts. Test the [call paths](../features/calling.md) across networks. |

Record the build, OS versions, connectivity, outcome and any assistance each person needed. Keep codes, keys, account identifiers and content out of the record.

## TestFlight results on 21 December 2026

These checks used 1.0.0 (20261219.1323) on an iPhone 18 Pro Max and iPad Pro 11-inch (4th generation) running 27.4, and an iPhone 18 Pro running 27.3. The first two devices shared an Apple Account. The other phone used its own. Two disposable Paeonia accounts used synthetic content over Wi-Fi. A temporary test grant covered the subscription. Setup supplied a time zone without uploading a photo.

- **Queued message after removal.** The iPad showed one message as sent and a second as sending in Airplane Mode with Wi-Fi off. The first phone removed the other devices and chose Later. The iPad signed out on reconnect. The queued message never appeared on the server or either phone, including after recovery and pairing again. A new message from the recovered iPad reached both phones.
- **Delayed iCloud Keychain delivery.** Canceling the save left the replacement key on the phone. The iPad signed in again but could not open history, even after retrying. After the phone saved the key, the iPad recovered without an approval code. It opened messages sent before and after removal.
- **Pairing again.** The second partner left and relaunched the app. Both installations of the first partner lost access. After a new invitation, each partner chose to restore history. All 16 groups matched on all three screens. History returned, new messages arrived in both directions and no old access warning remained.
- **Recovery with the source offline.** The iPad replaced the key again. The first phone signed back in and waited for the key. The iPad saved an encrypted profile change and the replacement key. With the iPad in Airplane Mode and Wi-Fi off, the phone opened the new profile value and all five expected messages without manual approval.
- **Production widget.** The owner brought the drawing widget into view on the first phone. After the second phone sent a drawing, the Home Screen changed from the placeholder to that drawing without opening the app or tapping refresh. The production push records also showed successful delivery to APNs.

These results cover the paths above. There has been no independent security audit.

## Release decision

The [Keychain rehearsal](../../ios/PaeoniaAppTests/Encryption/RealKeychainJourneyTests.swift) uses real local Keychain APIs and a simulated directory. The [single-installation rehearsal](../../ios/PaeoniaAppTests/Encryption/EncryptedReviewJourneyTests.swift) uses the app gateways and a disposable local Convex deployment. It supplies test logins and a subscription grant. It exercises both identities, mutual verification, profiles, a note, photos, local search, daily answers and chat. With the [private invitation variant](../../ios/PaeoniaAppTests/Encryption/EncryptedReviewJourneyTests+PrivateInvite.swift), two isolated accounts run on the same simulator. It checks the entire invitation from the message text through the signed agreement. It cannot confirm what a messaging app or the OS delivers. Both tests end the disposable relationship by reporting one selected message. Keep this last step out of instructions for a reviewer using live accounts.

Rehearse the reviewer instructions from a clean install of the [signed candidate](encryption-record.md). Record whether a reviewer can sign in and access paid features without help. Check account switching separately. The local checks bypass those steps and cannot establish that the instructions work in a distribution build.

[Apple’s review guidelines](https://developer.apple.com/app-store/review/guidelines/#app-completeness) require working access and any resources needed for review. A fully featured demonstration mode for security or legal reasons requires prior approval. The local encryption illustration and developer scenarios are insufficient. If account switching or reviewer access fails, resolve it before submission.

Reassess [export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) against the actual binary, including CryptoKit, protocol code and bundled WebRTC. Record the determination and any required [documentation](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation/) before uploading to TestFlight or App Review. The [release checklist](checklist.md#first-encrypted-candidate) records the current answer.
