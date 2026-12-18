# How Paeonia protects a couple’s content

Technical draft for the encrypted 1.0.0 candidate. No outside party has reviewed this design or its code. See the [verification plan](encryption-checks.md) and [operations guide](operations.md).

## Scope and status

This draft describes `main` after the removal of legacy support (`refactor/remove-legacy-compat`, December 2026). The app has no unencrypted mode. The backend refuses private content that the phone has not sealed, from every account ([`requireSealed`](../../backend/convex/lib/encryption.ts)), and the app fails to read a plaintext field where it expects a sealed one. Build 20261207.2259, pulled from App Review on 2026-12-17, had no end-to-end encryption, and 1.0.0 can neither read nor import what it wrote.

Phones seal messages, answers, photos, videos, voice messages, drawings, letters, the words and places in memories and plans, story captions, descriptions and transcripts, shared locations, battery readings, the name a person sets, partner nicknames, whether busy status came from a Focus filter, and private game choices. The service reads the metadata listed under [Who can open a message?](#who-can-open-a-message) and anything a person sends on purpose, such as a report copy or a problem report. The [App Privacy answers](../release/app-privacy.md) say what that means for App Store Connect.

The main limits, each explained below:

- The service sees who is paired, when things happen, dates, file sizes, game moves and scores, presence, whether a person is busy and until when, and call times.
- The server decides when it releases an answer, a letter or a hidden game move. A dishonest server could release one early, though it could not read it.
- Stored messages have no forward secrecy. A device that holds a key can open the history that key covers.
- A device list shows what the service returned at the last check. It cannot prove the list is complete.
- A compromised phone, a partner who copies what they see, or a malicious app update can disclose content.
- Losing every way back to a key can lose history for good. Paeonia holds no spare key.

Checked so far, as of 2026-12-17:

- Tests in this repository: Swift unit and simulator tests, Convex handler tests and relay tests. The [verification plan](encryption-checks.md) lists them.
- A ProVerif model of the typed invitation and a fuzz harness for its CPace bridge, described under [Typing an invitation](#typing-an-invitation).
- Automated and model code reviews.

Not done yet:

- A recorded run of the [encryption checks](encryption-checks.md) at the signed candidate commit, including physical devices, extensions, real iCloud Keychain sync, and direct and relayed calls.
- A [release record](../release/encryption-record.md) for a distribution-signed 1.0.0 build.
- Any outside review or audit.

Until the first two exist, public copy describes the design and makes no claim about a particular build. It never says the code was audited or independently reviewed.

## Who can open a message?

The author’s approved devices can open their copy. The current partner’s approved devices can open the shared copy. The same model covers photos, recordings, drawings, letters, answers and the private parts of shared plans and games. A personal draft has no partner copy. A shared photo has its own file key. Paeonia can deliver the bytes without that key.

The service knows which accounts belong to a couple. It sees identifiers, timestamps, message relationships, broad media types and sizes, sharing choices, dates needed for reminders, time zones, quiet periods, question and topic identifiers, answer types, letter delivery rules and times, call timing, game turns, scores and some comparison results. Account, billing and sign-in providers process their own records. A person can send separate, readable material to support, including selected evidence, problem reports and screenshots. A recipient can copy, photograph or share what they see. A device’s lock screen, contacts, local search, saved exports and system integrations can also expose information to someone with device access.

## How to check a partner

For a first connection, scan the invitation in Paeonia, send the private link or enter both groups of six characters. Keep the whole invitation private. Anyone holding it could use it. The recipient chooses whether to join. The celebration marks joining. Sharing opens only after both devices verify the connection. They can take turns online. The device that displayed that particular invitation must take part. A second installation gets its own typed code. Choosing **New code** replaces all versions of the old invitation. An optional check under **You → Encryption & devices** cannot change trusted keys or approve a device.

The [invitation](../../ios/PaeoniaShared/Encryption/EncryptionPrivateInvitation.swift) carries an invitation ID, expiry, a 256-bit HMAC key and an HMAC-SHA256 commitment to the inviting account. The [public route](../../backend/convex/lib/privateInvites.ts) can narrow the eligible pair. It cannot authenticate either person. The recipient checks the commitment and proposes a first epoch. A separate HMAC domain covers the invitation, both account hashes, epoch context and both key envelopes. The inviter checks it before accepting. Both still verify device certificates, signatures and their own key envelope. The [local record](../../ios/PaeoniaShared/Encryption/EncryptionInvitationStore.swift) binds an outstanding check to one relationship and one signed proposal across lost replies.

The [invitation QR](../../ios/PaeoniaApp/Features/Encryption/PairCode/EncryptionPairQR.swift) encodes the same private credential as the link. It has a separate prefix and checksum so scanning an unrelated or damaged symbol cannot silently submit a public code. The checksum only detects errors. The account checks above still apply. Keep this QR private and replace the invite if someone else has seen it.

Delivery relies on the channel the couple chose. The app sends the credential in a native `paeonia://connect/` link, separate from the App Store link, and accepts an explicit paste of the full message. The public `join` route is distinct so truncating a private link cannot silently switch to the six-character flow. It does not put the credential in the website URL. An HTTPS fragment could be read by the page when a universal link opens in a browser. Another installed app can [register the same custom scheme](https://developer.apple.com/documentation/xcode/defining-a-custom-url-scheme-for-your-app). The messaging service, clipboard and anyone with access to that message are outside Paeonia’s control. Use an independent comparison if unsure.

An older six-character invitation only identifies a pending invitation. A short lookup alone cannot authenticate a key. When automatic verification is unavailable, check with someone you recognize outside Paeonia. Stop if anything differs.

- **In person.** On a trusted phone, the inviter scans the live QR code directly on the other phone and confirms. The person who joined must see **Codes match** on the inviter's screen before confirming on their own phone. Never send or scan a screenshot. A copy exposes the temporary secret and can let someone answer the challenge remotely.
- **On a call.** Call a number you know. The person who joined reads all 16 groups of four characters aloud. The inviter compares each group and confirms first, then the reader confirms. Both phones show the same code. It interleaves the two independent 128-bit account fingerprints, one group at a time.

The [v2 QR code](../../ios/PaeoniaShared/Encryption/EncryptionPartnerComparison.swift) carries a fresh 128-bit secret, a timestamp and an HMAC over the direction, both account hashes, relationship, generation, predecessor, proposal state and timestamp. It expires after five minutes. Only after confirmation does the scanner send a [signed proposal](../../ios/PaeoniaShared/Encryption/EncryptionEpoch.swift) with a proof bound to the QR challenge, epoch context, account hashes and both key envelopes. The QR secret stays off the service. A valid reply lets the other phone ask for confirmation. It cannot stand in for seeing the result in person.

If interrupted, use a fresh QR code or call a number you know and compare again. The waiting phone can show a new QR bound to the pending proposal. If a phone lost its own confirmation, it may need to scan again too. A repeat check in Settings only shows the result on the scanning phone.

After removing devices, [the signing phone](../../ios/PaeoniaShared/Encryption/EncryptionRotationCheck.swift) can still recognize an unchanged partner from its own pinned agreement. Only the partner needs to check the new key in that case. Automatically trusting a replacement signed by an old phone would let a missing phone choose its successor. If neither device can confirm the other, both check.

A match cannot identify who holds a phone, which people can unlock an Apple Account, or whether the installed app handles keys honestly. A device list reflects certificates the service returned at the last check. It cannot prove the list is complete. Removing a device replaces keys for future sharing and requires another comparison. A removed device can retain what it already had. An offline phone cannot learn about a removal until it reconnects.

While both people have the check open, the [current choice](../../backend/convex/partnerChecks.ts) guides the other person to the corresponding action. When both choose at once, the service keeps the first. A later choice replaces it. Starting a camera and confirming a match always require a local action. A separate [navigation key](../../ios/PaeoniaShared/Encryption/PartnerCheckChannel.swift) conceals the method from a passive service. It uses the account keys still under comparison. A dishonest directory could influence the prompt. Neither the method nor the timing proves identity. The service expires it after ten minutes, so a call to compare the code can take that long.

### Typing an invitation

Only the first six characters reach [lookup](../../backend/convex/typedInvites.ts). They point to a single inviting installation. The second group is a uniform 30-bit secret generated there. Keep the two groups together. Entering the first half of a new code cannot authorize a public join.

The [devices](../../ios/PaeoniaShared/Encryption/TypedInvitationExchange.swift) run a [balanced password-authenticated exchange](https://www.rfc-editor.org/rfc/rfc8125.html#section-4) with explicit mutual key confirmation. The transcript binds the deployment, invitation, device slot, expiry, relationship, first generation, roles and both certified account and device identities. A verified result derives a new secret for the signed invitation proof above. Neither the private group nor an offline password verifier is part of the request. The CPace secret is never a content key.

Each side [reserves one attempt](../../ios/PaeoniaShared/Encryption/TypedInvitationStore.swift) in device-only storage before sending. One active guess against one uniformly generated group has a one in 1,073,741,824 chance of success. Reusing a code after losing local state, entering it on several installations or giving someone else the full invitation changes that risk. Retries replay the same signed packet. A changed peer packet cannot restart the exchange. Signing out removes the secrets. The attempt record applies across accounts on this installation. If verification fails, compare directly. Reporting a mismatch keeps this device on the manual path for this key change, even after a restart.

The [pinned CPace implementation](../../scripts/pairing-crypto/README.md) uses draft 06. Cure53 audited the upstream 1Password library in 2022, at an earlier revision than the pinned one. No outside reviewer has checked Paeonia’s integration: the bridge, entropy hook, password limits and protocol. Three internal checks stand in for that review, and none of them proves the code correct.

- A [ProVerif model](../../.agents/skills/typed-invitation-model/SKILL.md) of the exchange and the first proposal finds no offline guess, and no verified result without a partner that agrees on every bound value. It finds the expected attack in each broken variant. The skill has the command and lists what the model leaves out, including the guards it cannot see.
- The `TypedInvitation*` suites play a [dishonest service](../../ios/PaeoniaAppTests/Encryption/TypedInvitationAttacker.swift) against the one-attempt rule and each failure path. [Random command sequences](../../backend/convex/typedInvites.transition.test.ts) do the same to the relay.
- A [fuzz harness](../../scripts/pairing-crypto/fuzz/README.md) runs the bridge against an independent model under AddressSanitizer. `scripts/pairing-crypto/check` replays its corpus.

## A replacement phone

- **Your Apple Account.** A random recovery secret can synchronize through iCloud Keychain. An encrypted personal backup needs that secret. Seeing a synchronizable item locally does not prove that another device received it. A person who controls both a signed-in Apple device with that secret and the Paeonia account may be able to restore history.
- **Another approved device.** The new phone creates a separate, private 128-bit code. Type it on the approving device after checking which phone requested access. An approval lasts at most ten minutes and can be consumed once. Never send this code to support. It is different from the partner comparison code.
- **Your current partner.** An explicit, narrower approval can restore previously shared history and individually eligible released items. Unreleased letters, hidden choices, view-once files and personal drafts have no such grant. A later approval can cover more released items. Approval cannot recreate the former personal secret.

Losing every route may permanently prevent access. Starting over creates fresh keys. Every new personal key, from starting over, a partner's approval or removing devices, first [ends the person's other sign-ins](../../ios/PaeoniaApp/Services/Encryption/OtherDeviceSignIns.swift). Each of those installations removes its data the next time it opens. If the app can't confirm those sign-outs, the key stays as it was. A delayed recovery secret or a device that still holds a superseded key can sometimes restore earlier access. Only a successful check confirms that recovery. Paeonia has no override.

Each reinstall counts as another device. At 32 approved installations, a phone with the current personal key can [start a new list](../../ios/PaeoniaShared/Encryption/EncryptionCoordinator+Enrollment.swift). On confirmation the app first [ends and rechecks the other sign-ins](../../ios/PaeoniaApp/Services/Encryption/OtherDeviceSignIns.swift). It then revokes their device certificates, rotates the key and keeps the history the previous key could open. A new installation at the limit needs a fresh comparison. You can remove the other devices from Paeonia immediately. The replacement secret stays off iCloud Keychain until an approved device explicitly saves it. The app asks about trust in the Apple Account at that point. It can synchronize signed receipts and encrypted backups separately. Follow [Apple’s lost-device instructions](https://support.apple.com/en-us/101593), including the separate guidance for Find My and insurance claims.

## Technical boundaries

The [account directory](../../ios/PaeoniaShared/Encryption/EncryptionDirectory.swift) separates account keys from per-installation signing and agreement keys. Each installation has a certificate signed by the account key. The app also checks the active pairing, remembered keys and the chain of signed records. A login alone cannot add a trusted installation to a current archive. It can initiate replacement and disrupt availability. A different account key requires the partner’s explicit recheck.

Signing out keeps the installation's keys on the device, so the same person can sign in there again without a new approval. Before the session ends, the installation [signs its own sign-out](../../backend/convex/encryption.ts), and the person's other devices leave it off their list until it signs in again. A login without that installation's key cannot hide it. Its certificate still verifies what it signed, including the current relationship key. A sign-out without a connection leaves it on the list. Removing devices still revokes it.

The [pair exchange](../../ios/PaeoniaShared/Encryption/EncryptionKeys.swift) uses CryptoKit’s authenticated P-256 HPKE suite with HKDF-SHA256 and AES-256-GCM. For a [device transfer](../../ios/PaeoniaShared/Encryption/EncryptionRequest.swift), the approving phone also needs a preshared key derived from the new phone’s private code. The service receives a commitment, the public request and a signed encrypted response. The response authenticates the request transcript. See [HPKE, RFC 9180](https://www.rfc-editor.org/rfc/rfc9180) and [CryptoKit HPKE](https://developer.apple.com/documentation/cryptokit/hpke).

The [content format](../../ios/PaeoniaShared/Encryption/ContentCipher.swift) signs a canonical dot-delimited record. The header contains the version, audience, author, relationship, epoch, installation, personal archive, field kind, object and revision. Personal records omit the relationship and epoch. The remaining fields contain the author key wrap, an optional partner wrap, ciphertext and the raw P-256 signature. A fresh 256-bit key protects each value with AES-GCM. The header and role distinguish the body from each key wrap. Receivers derive the expected context from the feature record and check it independently. Server checks cover membership, active keys, signature, size and associations. They cannot check the meaning of encrypted text.

A relationship epoch is one period of shared key material. [Domain separation](../../ios/PaeoniaShared/Encryption/EncryptionSession.swift) gives ordinary sharing, live traffic and each gated field distinct keys. The server withholds gated records until the applicable rule passes. A malicious release service could send a prewrapped record early to a partner with the epoch secret. This is a real trust assumption for letters, answers and hidden game moves. A partner-assisted recovery receives derived shared keys and selected item keys, never a full historical epoch secret. Live signaling is authenticated separately from the [WebRTC media path](../features/calling.md).

The [file format](../../ios/PaeoniaShared/Encryption/EncryptedMediaStream.swift) follows [Tink AES-GCM-HKDF streaming](https://developers.google.com/tink/streaming-aead/aes_gcm_hkdf_streaming) with 1 MiB segments, a 40-byte header and a distinct random key per file. A protected descriptor authenticates file context, lengths, ciphertext digest and decoding metadata. Each range check authenticates only the segments read. Retries reuse the sealed operation.

The service keeps the current encrypted backup and earlier public verification records. The phone retains the signed records it checked, including older encrypted backups. A late secret needs the matching receipt. If the service restores an older backup, it can verify an exact sequence of missing records again. A [saved certificate](../../ios/PaeoniaShared/Encryption/EncryptionSignerEvidence.swift) can confirm who signed an earlier change even if the backup predates that phone’s enrollment. It does not put that phone back on the active list. Repair accepts at most 32 missing account records and 32 historical relationship records per transaction. For larger gaps, keep the restore isolated and recover a newer verified snapshot. A [retry after partner approval](../../ios/PaeoniaShared/Encryption/EncryptionApprovedReplacement.swift) requires the same unexpired request and the same approval. The temporary code stays out of persistent storage.

After a restore, the [owner check](../../ios/PaeoniaShared/Encryption/EncryptionCoordinator+Restore.swift) compares the directory with signed records saved on the device. A replacement can sync its public evidence and encrypted backup while keeping its new secret on the phone. If the secret is missing, try the original device or wait for sync. Starting over requires a separate confirmation and cannot recover the missing key. If the phones remember different agreements, sharing stays paused. They can retry after repair or deliberately replace keys and check codes again. A conflicting owner history stays blocked.
The service can withhold, replay or delete data. Persisted trust records detect some rollbacks. They do not guarantee freshness for every content row, restore post-backup messages, or prevent a compromised endpoint, colluding partner or malicious app update from disclosing content. This design provides recoverable history. It does not provide forward secrecy for stored messages. See [chat boundaries and future migration](chat-encryption.md).

## How to verify a release

Record the exact source tree, locked dependencies, build settings, toolchain, signed app and extension metadata, test results and known exceptions. Follow the [private verification procedure](../release/encryption-record.md) and run the [release record check](../../scripts/encryption-proof/release-record) against that archive. A draft run only exercises the tool. A signature or a matching local hash does not establish that an App Store download was compiled from published source. For that stronger claim an independent builder would need the public inputs, a reproducible recipe and a documented comparison that accounts for Apple’s distribution processing. See [reproducible builds](https://reproducible-builds.org/docs/definition/).

The encryption has had internal tests and automated or model reviews only. These are not an outside audit, so public copy must never say the code was audited or independently reviewed. Should an outside review happen, give reviewers the [coverage inventory](../../scripts/encryption-coverage.json), runnable synthetic fixtures, a clean build and access to a disposable environment, and publish a scoped findings summary only after review and approval.
