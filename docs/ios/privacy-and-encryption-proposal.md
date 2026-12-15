# How two people can check who can read what

Private design proposal, 14 December 2026. All quoted words are drafts for the encrypted candidate. Keep them out of the shipped app and public site until the matching checks pass and Hjalmar approves them.

## Candidate decisions after the proposal

The setup screen leads with what the phone does. **Built for two** stays in the proposal for a broader introduction. The visibility guide opens in one tap. Device approval and partner comparison use separate codes. Settings list server-reported installations, recovery options, the last key check and signed-in access to earlier history. A local Keychain record cannot confirm a successful sync. Each screen puts the decision and its consequences first. The person can open the reasons and examples when needed. The draft copy and original estimates below explain the choices.

A private invitation is the normal path. After the person accepts, the phones check each other in the background. There is no code task when this works. Comparing codes stays available from Settings. When only one account key changes, the original signing phone can still recognize the other person. Only the partner checks the new code in that case.

Setup, device approval, a manual comparison and removing other installations each have their own two steps. The second removal step offers a separate iCloud Keychain save or **Later**. An iCloud check, a partner wait or a request that expires has no estimated progress. After deferring, the person can save from **Can’t check now?**, while waiting for their partner or from **Encryption & devices**.

When sharing pauses, explain why before showing a code. Mention a sign-out or a fresh start only when this installation confirmed the action. If a partner’s code changed, ask what happened. Either partner can show a code first. Both choose when to reveal their own.

Both optional ideas are implemented for testing. Scanning a QR code fills in a partner comparison, with manual entry still available. Nothing is approved until the person confirms and the app checks the current relationship. The illustration opens an app-owned image and a sample message on the same phone with temporary keys. It has no network, account, persistent retry store or camera dependency.

[Technical draft](../backend/encryption.md) · [Verification instructions](../backend/encryption-checks.md). Before publication, test live scanning, device-to-device Keychain sync, VoiceOver and understanding with couples. Have an independent specialist review the release revision. Automated code review cannot supply that assurance.

## Recommendation

> Built for two. And we intend to keep it that way.
>
> You write a message, answer a question, send a photo or leave a letter for later. Your device locks it before it leaves. You and your partner can open what you share on your approved devices.
>
> **What can Paeonia see?**

Use the first line once, above the explanation, not as a badge on every screen. “Intend” is honest about the long term, but it can sound tentative. Test the shorter **Built for two** with the same explanation. The most useful promise is the one the couple can check. Keep a route to the exceptions next to it. “Just us, always” would mislead anyone who shares an Apple Account, needs help with a report, or has an old copy on another phone.

Keep the current setup and You navigation. Replace long explanations with one decision at a time. Do not add a tour, lock icons on every photo, or another required consent. A person deciding whether to type a code should first know **who asked, what this gives them, and how to stop**.

### First use and pairing

1. **Before pairing** — “This phone locks what you write. Your own drafts stay yours. To get back in on a new phone, keep iCloud Keychain on or keep a device you can still use.” Offer **Set up encryption** and **How recovery works**. Mention if an answer or drawing is being saved to give to the future partner. Never describe a planned gift as permanently private.
2. **Private invite** — “Send this only to your partner. Your phones will check it together.” If either phone can’t finish, explain the pause on its own screen before asking anyone to use a code.
3. **When a manual check is needed** — “Check with your partner in person or call them on a number you know. Take turns reading the code on your own screen. Enter the one they read to you. Your codes are different.” Show **Your code** and **Your partner’s code** with grouped characters, VoiceOver reading each group and a full text entry option. Use **Check code**. Keep the existing sign-out route. A call inside an unverified relationship cannot establish the initial trust.
4. **If it doesn't match** — “These codes didn’t work together. Check who you’re speaking to before you try again.” Offer **Check again** and an independent exit. No “continue anyway”, public alert to the partner or request for a screenshot.
5. **After both checks** — “You’ve checked each other’s keys. You can start sharing.” If the first person is still waiting, say “Your partner still needs to check your code.” Never show a completed check just because a relationship exists.

**What that check buys.** Each code identifies one account’s current public keys. A change to one account changes that person’s code. Both devices sign the agreement covering both accounts, the relationship and the previous key record. If you know who is reading the other code, the exchange helps detect a substituted key. It cannot prove a legal identity, identify who is holding a phone, prove nobody copied a message, or verify the app itself. A new device using the same account key can join without changing the pair code. A check of the partner’s key and approval of a new device are separate acts.

### You → Encryption & devices

Keep **Encryption & devices** beside **App lock** and **Privacy and safety** below the profile. Keep reporting, blocking and leaving separate from device approval. Use the existing grouped list, inline title, plain glyphs and a single action sheet for a request. Mark an action needing attention with the accent. Give a completed check a short text label. Use red only for irreversible steps. Show one status per line and support large type with stacked values. Do not put codes, relationship details or a partner’s name in notifications.

| Row | Draft for a known state | When uncertain or changed |
| --- | --- | --- |
| Sharing with your partner | “You’ve checked each other’s keys” · **Check again** | “One of your keys changed. Check with your partner again before you share.” When offline, “Can’t check for changes right now.” |
| Your devices | “This device” and “Another device · Added 12 December” · **Lost a device?** | “These devices were approved for your account. Some may no longer be in use.” Never infer last use, model or physical possession. |
| Requests | “A device is asking to open your history” · **Review** | Distinguish own-device and partner requests. “Didn’t ask for this? Decline.” Show the actual expiry. Never approve from a notification. |
| Recovery | “This phone has a key set to use iCloud Keychain” · **How to check** | “No iCloud key found on this phone yet. Check your Apple Account and try again.” Never display “Backed up” on a local write. |
| Earlier content | “Some things were saved before encryption” · **Review** | Show incomplete and skipped items. Do not imply that upgrading erases old backups or covers a partner’s earlier uploads. |
| What can Paeonia see? | A short list with examples, below | Put the disclosure details on the reporting screen too, before upload. |

Treat this as a view of the latest successful check. Read current state when the person opens it. If that fails, keep “Can’t check” visible. A saved check time would need local persistence and a rule for stale results. The candidate has no reliable history of checks, no proof of successful transfer to another Apple device and no complete inventory of copies. Do not add simulated timestamps or a system-wide green tick.

**Lost device** — “Remove your other devices from Paeonia now. Your partner will need to check your new code. Anything already saved can stay on those devices.” Follow [Apple’s steps](https://support.apple.com/en-us/101593) for Find My and claims before removing the device from the Apple Account. The separate iCloud save asks whether the person trusts every device on that Apple Account. Paeonia ends other Paeonia sessions and changes keys. It cannot check the Apple device list, erase saved copies or end a call already in progress.

### Recovery in the order people should try it

| When | Draft copy |
| --- | --- |
| A new phone | “Signed in? Give iCloud Keychain a moment. Check that you’re using your own Apple Account and that Passwords & Keychain is on.” **Check again** |
| Another approved device is available | “Use a device where Paeonia still opens. Enter this new phone’s code there. This lets your new phone open your own history, including things only you could see.” **Use another device** |
| Only the current partner can help | “Your partner can help you get back things you’ve already shared. They can’t bring back your private drafts or a letter that hasn’t opened yet. This gives you a new key. You’ll both need to check your codes again.” **Ask my partner** |
| The partner’s decision | “Is it really your partner asking? Check with them outside Paeonia. Approving helps that device read your shared history. You can decline.” Give **Decline** equal prominence. |
| None of these works | “If you lose every way back to your keys, Paeonia can’t unlock your old photos or messages. Starting over gives you a new key. It won’t bring your old history back or erase copies your partner has.” **Try recovery again** first. Confirm **Start over** separately. |

Pair codes are for comparing identity keys. A recovery code on a requesting phone is a short-lived **private approval code**. It grants access in the right approval flow. Say “Only enter this on the device helping you. Paeonia will never ask you for it.” Never invite anyone to send it to support. Warn anyone using a shared Apple Account that a device with their Paeonia login and synchronized key can gain access without asking them again. Partner approval is voluntary, limited to the current relationship and cannot replace the personal key. Deleted, expired, view-once or otherwise unavailable items are never promised. Avoid promising a particular wait for iCloud.

## “What can Paeonia see?” — draft

**What stays between your devices.** “Paeonia can’t read your encrypted messages, photos, recordings, answers or letters. That goes for the words you put in memories, the places you save, your drawings and the location you share. Your own private drafts use your key. Your partner gets what you choose to share.”

**What helps the app work.** “Paeonia knows which accounts are together, when something is sent or opened, and the kind and size of a file. It can see dates such as visits and birthdays, your streak, game turns and scores, and when and how long you call. It can tell when location sharing is on. These details can say a lot about you.” Expand for sign-in and device identifiers, network addresses, reminders and quiet times, game moves and guess distances, subscription records and technical diagnostics.

**What waits.** “Paeonia decides when to pass along a letter or reveal an answer. It can’t read the words inside. A mistake in delivery could let your partner open something early.” The author’s phone can report that the two latest locations are near each other while both partners share. A planned visit can also trigger delivery on the first evening, even if they pause sharing.

**When you ask for help.** “We can read what you send to support, including screenshots. If you report something, we see the report and any parts you choose to include. You can report without sending the message or photo.” Show what is sent automatically with a problem report separately from optional evidence. Name the actual operator in the expanded notice. Do not portray a founder working alone as a large safety team.

**On your devices.** “Someone who can open your phone may see what’s there. Check what your widgets and Lock Screen show. Your partner can keep a copy. Removing a device or leaving can’t take that copy back.” Explain that downloaded exports are readable files. Calls can expose network addresses to the other person. Weather requests use an approximate place on the phone requesting the forecast. Sign-in, purchases, calls and weather involve other services with their own records.

**What came before.** “Earlier builds saved some things without this protection. Moving them to encryption can’t change what was already copied.” Give a precise access and retention answer for the real environment before publishing this line. Avoid suggesting the unencrypted 1.0 review candidate already offers this protection.

## Two optional ideas considered in the proposal

**Scan each other’s codes.** For people together, two scans could remove 64 typed characters across the pair. Encode the existing directional check, version and purpose. Check the live relationship on both sides, reject the wrong direction, stale keys and approval codes. Use an in-app scanner with no photo saving, web links or upload. Keep full manual entry for distance, low vision and denied camera permission. Do not shorten the code or replace it with matching emoji. A shared safety number would require a separately reviewed check. [Signal’s explanation of safety numbers](https://support.signal.org/hc/en-us/articles/360007060632-What-is-a-safety-number-and-why-do-I-see-that-it-changed) is useful for the distinction between checking keys and knowing who holds them. Paeonia’s current codes differ by direction.

**A local illustration.** Begin with a three-line example in the explanation. Only build an interactive version if people still think support can open their photos. Keep it optional. Title it **How it works · Illustration**. “This example stays on this phone. It uses made-up keys and a sample photo.” Show a short provided note or app-owned flower photo, **What passes through Paeonia** with a small real ciphertext excerpt and the visible file details, then **Open on the other device** and **Try a different key**. Both example devices are simulated here. Failure should read “This key can’t open it.” No padlock animation or server traffic.

Use a fresh in-memory session for each side and a third unrelated key. Call the real signed text envelope and media stream/descriptor routines with an isolated in-memory retry store. Never touch the live account, Keychain, user photo library, camera, pasted text, export, analytics or production client. Keep the sample small. Discard temporary material on exit or backgrounding. Before accepting the illustration, prove the real output changes on a second run, bytes round-trip exactly, substitution fails, no requests or disk artifacts appear, and VoiceOver conveys the result without reading ciphertext. It demonstrates one example. It says nothing about the deployed service, all app paths, code signing or an independent audit.

## Claims, evidence and release holds

This is an engineering check against the working candidate. Read the tests alongside the implementation. A successful example does not establish a universal negative. Recheck the actual release build before approving copy.

| Proposed claim | Supporting implementation or test | What the check does not establish |
| --- | --- | --- |
| Shared text and files arrive encrypted | `ChatProtection`, `ContentCipher`, `EncryptedMediaStream`, `requireSealed`, `scripts/encryption-proof/run`. Two Swift clients recovered the original note and JPEG through local Convex. | Hold broad language until all feature, log, queue and backup checks pass on the integrated build. Hosted R2, old rows, explicit disclosures and copies made outside Paeonia need separate treatment. |
| Answers, letters, drawings and games respect their visibility rules | `DailyProtection`, `EncryptionSession.wrappingKey`, `lib/releasedHistory.ts`, `WidgetMediaProtection`, `WordGameProtection`, `SecretGameProtection`, `LiveFrameSeal`. | Server delivery controls timing. An answerer can lie about game results. The relationship key may already exist on another device. No promise of cryptographically timed delivery, future secrecy after key compromise or universal revocation. |
| A couple can check each other’s keys | `VerifiedPair.code`, `RelationshipEpoch`, `EncryptionCoordinator+Pairing`, `EncryptionRestoreTests`. The check uses 32 hexadecimal characters per direction. | Manual contact is essential. QR entry still requires confirmation. No public key transparency log, complete device list for the partner or independent proof of identity. A key change gives no reliable reason for the change. |
| Which devices and keys are current | `EncryptionAccessState`, `EncryptionSettingsView`, `directory_state`, pins, `replace_vault` and `restore_epoch`. | The directory shows approved installations with dates. It can omit devices and include old installs. “Sign out all other devices” changes future keys. It does not wipe phones. Test removal during pending releases, live calls and offline sends. |
| Recovery on a new phone | `EncryptionKeychain`, `EncryptionCoordinator`, `EncryptionRequest`, `EncryptionHistory`, `EncryptionTransferTests`, device and partner modes of the proof. | A synchronized item on one device cannot prove another received it. Two physical devices, delayed delivery, missing keys, mistaken reset and shared Apple Accounts need separate checks. A partner can help only with eligible shared items. No recovery by support. |
| What Paeonia can see | Convex schema and encryption coverage registry, relay ticket fields, push privacy tests, `LocationProtection+Meeting`, `CallSignalSeal`, local search. | Review logs and infrastructure separately. Widget content can be visible on a locked phone. Calls require real direct, relayed and handoff checks. Never promise anonymity or invisible metadata. |
| Help and reporting are deliberate exceptions | `ReportEvidenceTests`, `reportEvidence.test.ts`, `ProblemReportGateway`, `problemReports.ts`. | Before submitting a bug report, list the app and OS versions, device model, language, region, time zone, display, accessibility and notification settings that accompany it. Safety reports include target and event details even with no selected content. Evidence is supplied by the reporter. |
| Earlier data and exports | `LegacyImport`, `legacyImport.ts`, `legacyMedia.ts`, export registry and device ZIP proof. | An import authenticates the new copy, not its original creation. Deletion cannot recall someone’s export. Record skips, backup expiry, prior processing and historical keys before making retention claims. |

### Public technical material and verification

At launch, prepare a one-page plain-language answer and a separate versioned technical note. Describe who can read each class, which messages stay local, delivery timing, the three recovery paths, key changes, retention and failure modes. Document the protected fields and exclusions, wire format, signatures, key derivation, media stream, replay handling and test vectors. Include the current limitation from [the chat architecture assessment](../backend/chat-encryption.md). A later device-only chat model would need different explanations. Never suggest it ships today.

For a reviewer, freeze a candidate revision with a threat model, code and dependency list, environment and data-flow diagram, reproducible commands, synthetic accounts, test vectors, migrated data cases, outstanding device matrix and a responsible disclosure contact. Ask an independent mobile cryptography reviewer to examine key substitution, malicious service behavior, partner coercion, lost devices, local artifacts, notifications, recovery and rollback. Retest findings against the final revision. [OWASP’s mobile testing guide](https://mas.owasp.org/MASTG/) is a useful test checklist. Automated and model reviews are not an independent external audit. Publish scope, date, findings and remediation only after review and consent.

For a skeptical user, **You → version and build** plus an eventual release record is more useful than a hash pasted into Settings. Associate each candidate with its signed source revision, toolchain, dependency resolutions, build recipe, test results and hashes of retained pre-distribution artifacts. Have a separate builder compare the same inputs. [Apple’s code-signing process](https://support.apple.com/guide/security/app-code-signing-process-sec7c917bf14/web) authenticates signed code. It cannot prove correspondence to published source. App Store packaging and device variants need their own comparison. Use [reproducible](https://reproducible-builds.org/docs/definition/) only for artifacts independently reproduced byte for byte. No such result, binary transparency or independent audit has been established here.

For recovery help, link [Apple’s Keychain settings](https://support.apple.com/en-us/109016) and explain that [Keychain synchronization](https://support.apple.com/guide/security/secure-keychain-syncing-sec0a319b35f/web) is controlled by the person’s Apple Account. Do not claim the app can inspect Apple’s remote copy or promise a delivery time.

## Original priority and effort

Estimates are additional engineer-days on the current candidate, including English and Norwegian copy, accessibility and functional tests. They exclude the underlying encryption work, external review, recruiting and elapsed time for Apple or hardware.

| When | Scope | Effort |
| --- | --- | --- |
| Before launch | Tighten the existing setup, pairing and recovery copy. Explain the cost before approval or starting over. | 1–2 days |
| Before launch | Group real device, recovery, partner and key-change states under You. Include waiting, unavailable, earlier items and a route out. | 2–4 days |
| Before launch | Short visibility breakdown and disclosure review on the relevant screens. Match product, privacy and support descriptions. | 1–2 days |
| Before public claims | Reviewer packet, public technical draft, signed release record, device evidence and a rehearsal with support. | 3–5 days plus external review |
| Later if needed | Two-way QR with accessible manual fallback and cross-purpose rejection tests. | 3–5 days |
| Later if needed | Local message/photo illustration with isolation tests. A static worked example costs less than a day. | 3–5 days |
| Later research | Independent rebuild comparison on one clean machine, then decide whether a public verification tool is tenable. | 2–4 days for feasibility only |

**Usability check.** Ask five couples, including people pairing at a distance and using VoiceOver or large text, to explain who can read a photo, identify an unexpected approval, recover without the old phone, and point out what support sees. Observe an incorrect code and a delayed Keychain result. Use synthetic content only. No one should approve the wrong request, send a code to support, or think a backup is confirmed. Require at least four of five couples to complete each normal flow unaided. Fix critical misunderstandings even if the rest finish. This is a proposed study. No participants have been contacted.

**Open decisions for Hjalmar**

- Should the full line appear in introductory material? Test it beside the shorter “Built for two” outside the setup flow.
- Can a couple find both the device list and **Report** quickly on You? Test both tasks without telling them which row to choose.
- How often do couples need help comparing codes? Test QR in person and manual entry on a familiar call. Keep both methods available.
- What source, build evidence and independent assessment can be made public? I favor a scoped technical note, release records and a reviewed findings summary before offering a stronger verification claim.
