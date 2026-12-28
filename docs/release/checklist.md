# Release checklist

How to ship an update, and what is still open. Finished items are deleted.

## Ship an update

1. **Version and notes.** Raise `MARKETING_VERSION` in `ios/Version.xcconfig` above the last `v*` tag. Write the release notes with the `paeonia-ios-whats-new` skill, which also fills in the version's entry in `ios/app-store/review.json`.
2. **Checks.** From a clean worktree at a pushed `main`, run `swiftlint --quiet`, `./scripts/xcode-build-agent.sh --json`, `./scripts/xcode-test-agent.sh --ui --json` (this is the one full UI suite run per release, so start it on a quiet Mac), `bun run build`, and `npm run typecheck` and `npm test` in `backend/`. Say which ones you skipped and why.
   Then record onboarding on the new build, from the welcome screen to Us, for the person inviting and the person invited. Compare it with the last release side by side, and ask the developer about any animation that is gone or shorter.
3. **Backend.** If `backend/` or `relay/` changed since the last deploy, run `scripts/deploy-backend` before the build reaches anyone.
4. **Build and upload.**

   ```sh
   OUT=~/.local/share/paeonia-release/builds/$(git rev-parse --short HEAD)
   xcodebuild archive -project ios/Paeonia.xcodeproj -scheme App -configuration Release \
     -destination 'generic/platform=iOS' -archivePath "$OUT/Paeonia.xcarchive" -allowProvisioningUpdates
   xcodebuild -exportArchive -archivePath "$OUT/Paeonia.xcarchive" -exportPath "$OUT/export" \
     -exportOptionsPlist ios/app-store/ExportOptions.plist -allowProvisioningUpdates
   bun run asc builds upload --ipa "$OUT/export/Paeonia.ipa" --if-exists skip --verify-timeout 5m
   ```

5. **App Store version.** Create it with manual release, upload the metadata and attach the build.

   ```sh
   bun run asc versions create --version <version> --platform IOS --release-type MANUAL
   bun run app-store metadata --apply
   bun run asc versions attach-build --version <version> --platform IOS --build-number <build> --wait
   ```

   Apple drops a leading zero in the time, so build `20261222.0550` attaches as `20261222.550`.

6. **Review.** Submit only when the developer has said so.

   ```sh
   scripts/review-partner/setup --apply       # new reviewer, buyer and Alex
   bun run app-store review                   # plan and the notes Apple will read
   bun run app-store review --apply --submit
   ```

7. **After approval.** The developer releases the version. Publish what the open items below hold back for it. Then tag the build's commit with `git tag -s v<version> <commit>`, naming the build number and release date as `v1.0.0` does, push the tag, and run `scripts/review-partner/setup --end --apply`.

The review reuses one [recording](app-review-recording.md), and its notes say which version it shows and what changed since. Record again only when a feature in it works differently. Rehearse on one iPhone only when sign-in, joining a partner, encryption setup, the subscription screen or Alex changed.

## Shipping standard

A version is ready to ship when:

- a real couple can sign in, pay, pair, use the core features, and recover from ordinary failures without developer help
- one partner can pay and both partners receive access through server-enforced entitlement
- private relationship content is protected by explicit server-side access checks, signed media URLs, local cache clearing, and relationship access-loss handling
- App Review can verify the app without needing two physical devices
- every public claim, screenshot, legal page, and privacy label matches the shipped build
- no reachable surface contains test, placeholder, or "not ready" language

## Open items

- [ ] Publish 1.1's paragraph about Search in the privacy policy on the day 1.1 goes on sale, not before, because 1.0.2 saves nothing for Search. The developer approved the text on 26 December. First check that Search still recognises no faces, keeps everything on the phone and out of backups, and deletes it as the text says. Then run `git apply docs/release/policy-1.1.patch`, set `updated` for the privacy policy in `legal.en.ts` and `legal.no.ts` to that day, and delete the patch and this item. A push to `main` publishes the site.
- [ ] Update the privacy documents on the day 1.2.0 goes on sale, not before, because they describe the version people have. The DPIA becomes version 12, and the developer must sign it. The wording below is a proposal until the developer has approved it. Add the sentences of any later 1.2.0 fix here. First check that the code still does what each sentence says.
  - Sharing while the app is closed, in the DPIA. Replace "The server keeps one such yes per person and couple. A phone the person signs in on later takes it over without asking again, and then sends its position while the app is closed if iOS also gives Paeonia access to the location there all the time (`report_location_device_state` in `backend/convex/location.ts`). The person can turn it off on that phone." with "Each phone asks for itself, and a yes on one phone never turns it on for another, also when a backup is restored on a new phone (`report_location_device_state` in `backend/convex/location.ts`)."
  - The same, in row 5 of the processing record. Replace "(only after the person says yes to that separate question, which a phone they sign in on later takes over)" with "(only after the person says yes to that separate question on that phone)".
  - Search, in the DPIA. Replace "A message that somebody took back leaves the copy the next time a search compares it with the server, and Search never shows one it knows is taken back." and "A message taken back or a letter deleted on another phone can still turn up there until this phone has loaded the chat or the letters again." with "A message taken back or a letter deleted on another phone leaves all of this when somebody searches and the phone reaches the server. Without a connection, Search can still show one this phone has not heard about."
  - Flirt in Search, in the DPIA. Replace "A phone that cannot reach the server goes by the last answer it got, so after a no on another phone it can still show them until the server has answered." with "It shows none of them until the server has confirmed the yes since the app was opened, so a phone without a connection shows none."
  - Clearing the phone, in the DPIA. Replace "If the phone is still preparing a call photo or a memory at the moment its data is cleared, that one can be saved on it afterwards. We found no way for it to reach another couple." with "A call photo or a memory that the phone is still preparing at that moment is dropped and not saved."
  - App lock, in the DPIA. Replace "In a few places VoiceOver may still read out an answer or a line in a game that arrives behind the lock (`DailyQuestionExchange`, `AppLockModel`)." with "Behind the lock, VoiceOver reads none of the couple's words aloud (`ScreenAnnouncement`)."
  - Words from an earlier relationship, a new sentence in the DPIA after the one about clearing the phone: "A phone that held two relationships under 1.0 can keep unsent words from the first one. They are never shown or sent, and go when the person signs out, leaves or deletes the account."
  - Pausing during a call, in the privacy policy (`legal.en.ts` and `legal.no.ts`, with a new date). Replace "A call that started before the pause does not switch to the relay, so your partner's phone can still get your IP address until that call ends." with "If you pause during a call, the call moves to the relay. Your partner's phone already has the IP address you used before the pause. If the relay does not answer, the call goes on directly, and the app tells you that it can still show your partner your IP address." In Norwegian, replace "En samtale som startet før pausen, går ikke over til relétjenesten, så partnerens telefon kan fortsatt få IP-adressen din til samtalen er over." with "Hvis du setter posisjonsdeling på pause under en samtale, går samtalen over til relétjenesten. Partnerens telefon har allerede IP-adressen du brukte før pausen. Hvis relétjenesten ikke svarer, fortsetter samtalen direkte, og appen sier fra om at den fortsatt kan vise partneren din IP-adressen din."
  - The same, in row 6 of the processing record. Replace "except in a call that starts while the person has paused location sharing." with "except in a call that starts while the person has paused location sharing. A call that is already running when they pause moves to Cloudflare's relay."
  - The same, in the DPIA. Replace "A person who pauses location sharing during a direct call has to hang up and call again to hide their address. The app does not say so when they pause, and the privacy policy does. It takes a direct call, a pause during it and a change of network to give away a new address, and the address shows roughly which town the phone is in." with "When a person pauses location sharing during a direct call, the call moves to the relay. The partner's phone already has the address from before the pause. If the relay does not answer, the call goes on directly and the app says that it can still show the partner the address. Until the person shares again, the phone then uses no address it gets later except the relay's (`CallMediaSession.hideAddress`)."
- [ ] Test hiding the address in a running call before 1.2.0 goes to App Review. On 28 December a paused phone that changed its IPv4 address on the same Wi-Fi sent nothing from the new address to the partner's phone in ten runs, over our own relay. Through Cloudflare's relay, a paused call left its direct IPv6 path at once, with no direct packet after the pause. Three things are left:
  - A paused call where the relay doesn't answer, sharing again, and then a new address. The call must stay up.
  - A run where the phone's IPv6 address changes too.
  - Wi-Fi to mobile data on a phone with a SIM, together with the developer. Note only addresses, counts and times, never what the call carries, and delete the addresses afterwards.
- [ ] Before 1.2.0 goes to App Review, fix the photo that can get lost when two memories of the same visit become one. Found by reading the code on 28 December, and the same in 1.0.0 to 1.1. The person saves a visit memory without internet and adds another photo before it is sent. If their partner has already saved that visit, the phone queues the added photo again without its picture (`MemoryVisitJoin.swift`, `.attach`), so it never reaches the shared memory, and "Prøv igjen" ("Try again") can't help. Both people's photos must end up there. Check too whether a photo already hit by this is still on the phone and can be sent after the update.
- [ ] Before 1.2.0 goes to App Review, fix the unsent memory that gets stuck when a subscription ends and comes back. Found by reading the code on 28 December, and the same in 1.0.2 and 1.1. The paywall deletes the note of which keys the phone last opened (`hideRelationshipAccess`). With a new subscription, `HistoryRefresh` takes that as lost access and empties the memory on the phone, and the queued write is then stopped for good although it still has the words and photos. The phone must not believe it lost its key, a memory already stuck must be sent after the update, and nothing from an earlier relationship may ever be sent.
- [ ] Before 1.2.0 goes to App Review, fix the chat message that is lost when it is sent just as a subscription ends. Found by reading the code on 28 December, and the same in 1.0.2 and 1.1. The phone takes the server's refusal as final (`isPermanentChatFailure`) and marks the message in the chat cache only, and the paywall then clears that cache. If the subscription is back within 24 hours, the message must be sent by itself. After that it stays in the chat as "Ikke sendt" ("Not sent") with "Prøv igjen" ("Try again"). Messages the person deletes, and anything from an earlier relationship, are never sent.
- [ ] Keep France off sale. The current build declares `ITSAppUsesNonExemptEncryption` as `NO`. Before enabling France, complete the ANSSI declaration and check the App Store Connect compliance code.
- [ ] Confirm the EU trader declaration for Paeonia's subscriptions and paid extras. App Store Connect showed non-trader on 21 December. Check [Apple's criteria and public contact requirements](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/) before EU distribution.
- [ ] Confirm the Apple agreements stay active across the December renewal, and that an installation from the App Store can load the offers.

### Usability check and open decisions

Usability check. Ask five couples, including people pairing at a distance and using VoiceOver or large text, to explain who can read a photo, identify an unexpected approval, recover without the old phone, and point out what support sees. Observe an incorrect code and a delayed Keychain result. Use synthetic content only. No one should approve the wrong request, send a code to support, or think a backup is confirmed. Require at least four of five couples to complete each normal flow unaided. Fix critical misunderstandings even if the rest finish. This is a proposed study. No participants have been contacted.

Open decisions for Hjalmar:

- Should the full line appear in introductory material? Test it beside the shorter “Built for two” outside the setup flow.
- Can a couple find both the device list and **Report** quickly on You? Test both tasks without telling them which row to choose.
- How often do couples need help checking the connection? Test a scan in person and reading the shared code aloud on a call to a known number.
- What source and build evidence can be made public? I favor a scoped technical note and release records before offering a stronger verification claim.

## App Store Connect

Keep Apple silicon Mac and Vision Pro availability off. A Mac with a VoIP token can take a ring and fail to present it ([calling decisions](../features/calling.md#not-built)).

## Monitoring

Check crash reports, the [operator inbox and watchdog](../backend/operations.md#watchdog-and-security-alerts) and the support mailbox daily. PostHog only covers opt-in diagnostics. Check Apple's crash reports separately.

## Skipped by the developer

The developer decided on 2026-11-19, 2026-11-27 and 2026-11-29 not to run these device checks before 1.0.0. They stay listed so nobody mistakes them for passed.

- Sign in with Apple with Hide My Email. Apple offers it only on an Apple ID's first sign-in to the app. Nothing in the app reads the email address.
- Small iPhone layout pass at 375 points wide. The closed iPhone Duo passed at Large and AX5 ([accessibility gate](accessibility.md#november-2026-checks)).
- Video call on a real iPhone Duo, unfolded and closed, upright and on its side ([calling decisions](../features/calling.md#open-questions)).
- Minimum supported iOS version pass.
- The device release gate in [the accessibility gate](accessibility.md), including real VoiceOver and Voice Control journeys.
- Daily answer composer camera on a device, including refusing camera access once.
- Partner location while closed: moving about 1 km, and the end of a 1-hour pause, reaching the partner without opening the app. The developer moved around with location on and saw it update.
- "Download my data" that splits into several zip files (every 96 MB). A one-zip download worked end to end on 2026-11-17.
- Adding each Lock Screen widget in `PaeoniaWidgetBundle`, and countdown titles staying hidden on a locked phone, on the Lock Screen and in StandBy, until Face ID (`.privacySensitive()`).
- A purchase that fails.
- A media upload that the server refuses, which shows "Not sent" with Try again. Not a priority: offline on 2026-11-28, a voice message waited as "Sending" and went out when the network came back.

## Out of scope

Not planned unless the product decision changes: AI, public profiles, searchable users, multiple couples, a prompt marketplace, advanced photo editing, Android, a web companion app, a public social feed, ads, and an external media scanning vendor.
