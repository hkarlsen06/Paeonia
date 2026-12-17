---
name: typed-invitation-model
description: ProVerif model of the typed invitation (CPace exchange, context hash, both confirmations, credential, first proposal). Use before changing TypedInvitationExchange, TypedInvitation+Negotiation, the CPace bridge or PrivatePairingInvitation's proof, when adding or removing a context field, and when someone asks what review the typed invitation has had.
---

# Typed invitation model

`scripts/models/typed-invitation.pvl` is the typed invitation as a ProVerif process. The attacker is the service: it reads, drops, reorders, replays and forges everything on the public channel `c`, including the directory of account and device keys, and makes accounts and installations of its own. Two files ask the questions.

`typed-invitation.pv` runs any number of people, installations and invitations. Any row may leak, and anyone may type a row the attacker chose.

- **joinerVerified, inviterVerified** (promises 3 and 4). A phone that verifies has exactly one partner session with the same secret row, deployment, invitation, slot, lookup, expiry, couple, both account keys, both device keys, session ID and both packets. Injective, so a replayed or reflected confirmation finds no second partner.
- **joinerConfirmsSecond** (promise 4). The joiner sends its confirmation only after an inviter with the same view replied.
- **inviterAccepted.** The inviter accepts a first proposal only from the joiner it verified: the same proposal context, account hashes, both seals and relationship key.
- **joinerCredentialSecret, inviterCredentialSecret, joinerKeySecret, inviterKeySecret.** The attacker learns neither the credential nor the relationship key.
- **pairVerifies, pairAgreesOnAKey.** Sanity: an honest pair finishes. ProVerif must find the trace.

Every query but the sanity pair allows one exception: the row reached the attacker outside the protocol (`Compromised`).

`typed-invitation-weak.pv` asks **offlineSafe** (promise 2): `testedRow` is a weak secret, so nothing the attacker sees lets it test a guess offline.

Run it on depressed-louis from the repository root. It takes about 26 minutes on 4 cores:

```sh
louis-run 'node scripts/models/typed-invitation.mjs'                  # every variant
louis-run 'node scripts/models/typed-invitation.mjs current'          # one variant, every verdict, output kept
```

Each line reads `ok` when its variant breaks every query its `breaks` in `VARIANTS` names, each with an attack trace. `current` must hold all nine queries and find both honest runs. A variant that stops breaking a query means the model lost the power to see that bug.

Three variants are marked `unseen`: they remove a guard, must break nothing and must still let an honest pair finish. [Guards the queries cannot see](#guards-the-queries-cannot-see) says why. The runner fails when one starts breaking a query, so the record stays true.

ProVerif 2.05 is built from source in `~/opt/proverif2.05` on depressed-louis (`./build -nointeract`, OCaml from apt) and linked from `~/.local/bin/proverif`. Ubuntu has no package.

## Covered code

| Swift and Rust | Model |
|---|---|
| `TypedInvitationExchange.context`, `EncryptionAccount.transcript`, `EncryptionDevice.transcript` | `context`, `accountTranscript`, `deviceTranscript` |
| `EncryptionDevice.verified(under:)` in `context` | `if signed(jCertificate, jSigning) = joinerDevice`, and the same for the inviter |
| `TypedInvitationExchange.join`, bridge role 0 | `Joiner` |
| `TypedInvitationExchange.respond`, bridge role 1 | `Inviter` |
| `TypedInvitation.session`, `.randomness`, `Scalar::from_bytes_mod_order_wide` in `entropy.patch` | `sid`, `ya`, `yb` |
| pake-cpace `calculate_generator` with the bridge's `ChannelIdentifier` | `h2c(row, ctx, sid)` |
| pake-cpace `compute_isk`, `derive_verifying_key`, `UnverifiedNegotiation::tag` and `verify_tag` | `isk`, `macKey`, `joinerTag`, `inviterTag` |
| `scalar * point` and the identity refusals in `bridge.rs` and pake-cpace | `joinerPower`, `inviterPower`, `if K <> identity` |
| `TypedInvitation.Negotiation.init` (HKDF) and `credential` | `credential` |
| `PrivatePairingInvitation.issue`, `proof(for:)`, `authenticates` | `commitment`, `inviteProof` |
| `RelationshipEpoch.context` | `epochContext` |
| `RelationshipEpoch.makeProposal`, `Envelopes.challenge`, `KeyTransfer.seal` | the joiner's `epoch`, `challenge`, `seal`, signed output |
| `AutomaticPartnerCheck.checkFirstProposal`, `RelationshipEpoch.signedWith`, `verify`, `open` | the inviter's lines after `InviterVerified` |
| `TypedInvitation.Message.transcript`, `TypedInvitationExchange.send` | `frame`, each signed `out` |
| `TypedInvitationStore.stage` and `pairing.preview_pairing_invite` | `out(c, locator)` and the next `in` |
| `PrivatePairingInvites.typedCode`, `typedInvites.register`, `TypedInvitationStore.issue` | the inviter's first three lines and `row` |

Last confirmed to describe the code at commit `a59acd865`. Before you trust a pass, run `git log a59acd865..HEAD -- ios/PaeoniaShared/Encryption/TypedInvitation*.swift ios/PaeoniaShared/Encryption/EncryptionPrivateInvitation.swift ios/PaeoniaShared/Encryption/EncryptionEpoch.swift ios/PaeoniaShared/Encryption/EncryptionAutomaticPartnerCheck.swift ios/PaeoniaShared/Encryption/EncryptionKeys.swift ios/PaeoniaShared/Encryption/EncryptionArchive.swift ios/PaeoniaShared/Encryption/EncryptionDirectory.swift ios/PaeoniaApp/Services/Pairing/PrivatePairingInvites.swift backend/convex/typedInvites.ts backend/convex/pairing.ts scripts/pairing-crypto/bridge.rs scripts/pairing-crypto/entropy.patch scripts/pairing-crypto/build` and read each change against the table. Move the commit forward only after you have confirmed the model still matches.

## Changing the protocol

1. Make the change in the Swift or Rust, then the same change in the library. Keep one context field per line: the `context-without-*` variants each delete one.
2. Run the model. `current` must hold every query.
3. When `current` breaks a query, run that variant alone and read the trace in the directory it prints. Either the code has the attack, so fix the code, or the model takes a step the code can't, so fix the model and name the line of code that rules the step out.
4. For a new guard, add a variant that removes it and names the queries it must break. For a new context field, add its `context-without-*` variant.
5. When ProVerif stops finishing, find which process makes it grow before you wait longer: run `typed-invitation.pv` with `set verboseRules = true.` for a minute and count the selected hypotheses.

## What the model leaves out, and why each is sound

Each entry says whether the model gives the attacker more than the code does (sound: an attack on the code is still an attack here) or less (a blind spot).

**Symbolic cryptography.** Blind spot. Hashes, HMAC, HKDF, signatures and HPKE are perfect. One `hmac` stands for HMAC-SHA512 in the tags and HMAC-SHA256 in the proof; their keys (`macKey(key)` and the credential) never coincide. A point is `h2c(...)` raised to scalars, and the only operation is raising a point to a scalar you know. The attacker has no products of points, no negation, no inverse of a scalar and no small-order points (Ristretto255 has none). A result here says nothing about a flaw that needs those.

**Diffie-Hellman without an equation.** Blind spot. `joinerPower(pt(g, y), x)` and `inviterPower(pt(g, x), y)` both give `sec(g, x, y)`, with the joiner's scalar first. ProVerif did not finish with a commutative `exp`. Three things the real group allows are therefore missing:

- Raising both packets to one more scalar gives both phones the same shared point. pake-cpace stops that by hashing both packets into the key, which this model cannot confirm: `key-without-the-packets` finds no attack.
- Two joiners, or two inviters, never compute the same shared point from each other's packets. In the code the transcript order, the tags' different inputs and the bridge's refusal of its own packet separate the roles.
- A point raised to a scalar and then to that scalar's inverse does not come back.

**HPKE Auth lets the recipient forge.** Blind spot, outside the promises. Whoever holds the recipient's agreement key can make a seal that opens as if the sender made it. `seal` needs the sender's key. The recipient here is the inviter's account, and an attacker holding its key is a compromised account.

**The identity point.** More for the attacker. `identity` stands for the all-zero encoding and is the only point whose power is itself. The bridge's own zero check and its refusal of a peer packet equal to its own are left out.

**The reply is two outputs.** More for the attacker. `Yb` goes out before the identity check and before its tag. The bridge releases neither for a refused point.

**Folded fields.** A device transcript leaves out the device's agreement key: the account certifies it with the rest of the transcript, each device has one, and this protocol never uses it. The role labels, the version `1` and the `-` in the context and in the proposal context are constants. The context hashes the deployment and the four transcripts before joining them; the model joins them unhashed, which names the same values. `ci` and the two CPace role names are inside `h2c`.

**The lookup is in the context but untested.** `locator` reaches the joiner on the private channel together with the secret row, as on the screen, so the two phones cannot disagree on it and `context-without-locator` would break nothing. The app derives the context's lookup from the stored code the same way.

**Each phone's own side is its own.** Less for the attacker, and sound only through two pins. In the app a phone reads its own account and device from the service's directory, as it reads its partner's. `EncryptionDirectory.verifiedOwner` refuses a directory whose account or device differs from the ones this installation holds, and `AutomaticPartnerCheck.decision` requires `pair.own.transcript == endpoint.archive.account.transcript`. The model starts from the result: each phone uses its true account and device. Without those pins the service could show both phones the same forged key for one of them, and the context would agree on it.

**One context per session.** Each phone reads the directory once. The app binds the first context it computes (`TypedInvitationStore.bind`) and refuses any other, which the attack tests cover.

**The service chooses the deployment.** More for the attacker. The app compiles its deployment in. The model lets the attacker name it for each phone, which stands for two phones built for different deployments.

**Nobody checks that the partner is someone else.** More for the attacker. The app refuses a partner with its own user ID, archive ID or device ID. In the model a phone may pair with its own account.

**The joiner proposes at once.** More for the attacker. The app waits until the service shows its confirmation back before it uses the credential.

**The one-guess rule.** ProVerif does not count online guesses: a wrong guess leaves no trace it can query. Promise 1 rests on the attack tests. ProVerif also lets one phone's step repeat with the same scalar, which the app's stored attempt forbids.

**Signed frames.** Only the service verifies `typed-exchange1` signatures, so the model signs every packet and never checks one.

**Extra installations.** Every approved installation holds its account's private keys, so one the attacker controls is a compromised account, outside the promises. The attacker's own installations are uncertified, or certified by accounts it made.

**After the proposal.** The model stops when the inviter accepts the first proposal. Acceptance signatures, pins and content keys are outside it.

**No revocation or expiry.** Time and the `revoked` and `superseded` flags are absent. Expiry appears only as a context field both phones must agree on.

**Fresh values after the directory.** The app makes the session ID and randomness when the code is staged. The model makes them after the joiner reads the directory. The process is the same; ProVerif then keeps one pair per directory reading and can rebuild a trace for every attack.

**ProVerif's private channels.** More for the attacker. A row put on `typed` can be read by any number of joiners.

**offlineSafe runs on a smaller world.** `typed-invitation-weak.pv` has the two people of one invitation with any number of installations each. One installation shows the tested row once. Every installation of both people can type it any number of times. No other invitation exists, and nobody types a row the attacker chose. ProVerif does not finish with either: with attacker-known rows it had not converged after 45 minutes. This is the one result that rests on an argument outside the prover. A session on another row contains nothing derived from the tested row, and the attacker can compute all of it except the honest phone's device signatures and seals. Before its tags the tested exchange checks only device certificates, which account keys sign and no session does. After them it requires the credential. The other queries run with leaked and attacker-chosen rows.

## Guards the queries cannot see

Removing each of these breaks no query. The runner keeps that on record as an `unseen` variant.

- **`certificates-unchecked`.** Backed by the context and the pins above. Each phone hashes its own true keys and the partner keys it was shown into the context, so with a secret row the two agree on all of them whether or not a certificate was checked. The certificate matters once keys are used outside the exchange, which the model does not reach.
- **`proposal-signature-unchecked`.** Backed by the proof, which covers the whole proposal under the credential. `proposal-bound-by-nothing` removes both and breaks `inviterAccepted`.
- **`key-without-the-packets`.** Blind: see Diffie-Hellman above. ProVerif loses its proof of `inviterVerified` and finds no attack, so the runner requires exactly that verdict.

Not tried as variants: the session ID out of the generator, the HPKE context out of `open`, and one side's identity check alone. Until a variant removes one, a pass says nothing about that guard.

Two variants were too slow as first written. A joiner that skips the tag check, with its proposal left in, and an inviter that accepts a proposal without the proof while still checking its signature each ran past 20 minutes. `joiner-skips-the-tag-check` now stops at `JoinerVerified`, which keeps every attack on that event and finishes in seconds. The second is not in the runner, so whether the model sees a missing proof on its own is unknown.
