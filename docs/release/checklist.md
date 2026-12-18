# Release checklist

What must be true before Paeonia ships. Only open items are listed, and finished items are deleted. Each open item says why it is open: it needs a device or a person, lives in App Store Connect, or is a gap in the source.

## Shipping standard

Paeonia is ready to ship when:

- a real couple can sign in, pay, pair, use the core features, and recover from ordinary failures without developer help
- one partner can pay and both partners receive access through server-enforced entitlement
- private relationship content is protected by explicit server-side access checks, signed media URLs, local cache clearing, and relationship access-loss handling
- App Review can verify the app without needing two physical devices
- every public claim, screenshot, legal page, and privacy label matches the shipped build
- no reachable surface contains test, placeholder, or "not ready" language

## Before each submission

Start from a clean worktree with `main` pushed. Run `swiftlint --quiet`, `./scripts/xcode-build-agent.sh --json`, `./scripts/xcode-test-agent.sh --json`, `bun run build`, and `npm run typecheck` and `npm test` in `backend/`. Record any skipped one with the reason.

- [ ] Have someone new to the build [rehearse the review](app-review-recording.md) on one clean iPhone. With nobody available, a fresh agent given only the notes and the video drives it. Verify the first sample opens in under a minute without help, the separate purchase works and the video timestamps match the attached cut.
- [ ] Run the [review plan](app-review-recording.md#upload-and-submit) for the attached build. Confirm the notes, login and recording match in ASC and Alex is ready for this reviewer. Submit through the same command only when authorized.

## First encrypted candidate

- [ ] The encrypted candidate goes on version 1.0.0 with its own [review walkthrough](encrypted-review.md), verified without access to a real couple’s keys.
- [ ] Keep France off sale. The app uses standard algorithms beyond Apple's, which outside France need no export documentation, so `ITSAppUsesNonExemptEncryption` is `NO` (Apple stored the same answer for build 20261217.1735). Selling in France needs an ANSSI declaration uploaded to App Store Connect and the key set to `YES` with its compliance code.
- [ ] Complete the [encryption checks](../backend/encryption-checks.md) at the signed candidate commit, including device and extension checks, direct and relayed calls, delayed iCloud Keychain sync across devices, recovery without iCloud, loss, removal, new pairing and departure. On 2026-12-18 development-signed builds of `main` passed the device checks for locked and rebooted delivery, direct and relayed calls, a lost device, an installation without the key in iCloud Keychain, and leaving and pairing again, on two iPhones and an iPad. Repeat them on the signed candidate. The historical MVP deferrals below do not establish any of these properties.
- [x] The privacy policy, support page and terms describe the encrypted app since 2026-12-16, in English and Bokmål. Change them and the [date recorded at sign-in](../../backend/convex/lib/terms.ts) together. Enrollment does not imply acceptance.
- [ ] Match the [technical draft](../backend/encryption.md), bilingual policies, terms date, support instructions, screenshots and privacy labels to the tested binary. On 2026-12-17 the draft gained its scope, limits and status, and the policies, support page, site FAQ and [privacy manifest](../../ios/PaeoniaApp/Resources/PrivacyInfo.xcprivacy) were checked against `main` without legacy support. On 2026-12-18 the App Store screenshots (iPhone and iPad, English and Bokmål) and the website screenshots were re-shot from the current, end-to-end encrypted app, and the App Store sets were replaced. The same day the site went live with the new screenshots, and `bun run app-store metadata` found the 1.0.0 description in App Store Connect identical to the source. The published [App Privacy answers](app-privacy.md) matched that table when pulled on 2026-12-18. Still open: record distribution evidence for the signed candidate, and re-shoot the iPad Home Screen shot (01) in both languages. Its question widget still says “Your partner answered” and cuts “Your partner” off, where the build now says “They answered”. The iPhone Home Screen shot shows no such text and still matches. Seed the content through the app, as the header of `scripts/app-store-content` explains. The code has had no outside review, so never say it was audited or independently reviewed.

## Before launch

- [ ] Verify the homepage's encryption summary and FAQ against the first public build. Update the privacy policy and terms in both languages before changing the launch copy to describe encryption as available.

### Usability check and open decisions

Usability check. Ask five couples, including people pairing at a distance and using VoiceOver or large text, to explain who can read a photo, identify an unexpected approval, recover without the old phone, and point out what support sees. Observe an incorrect code and a delayed Keychain result. Use synthetic content only. No one should approve the wrong request, send a code to support, or think a backup is confirmed. Require at least four of five couples to complete each normal flow unaided. Fix critical misunderstandings even if the rest finish. This is a proposed study. No participants have been contacted.

Open decisions for Hjalmar:

- Should the full line appear in introductory material? Test it beside the shorter “Built for two” outside the setup flow.
- Can a couple find both the device list and **Report** quickly on You? Test both tasks without telling them which row to choose.
- How often do couples need help checking the connection? Test a scan in person and reading the shared code aloud on a call to a known number.
- What source and build evidence can be made public? I favor a scoped technical note and release records before offering a stronger verification claim.

## App Store Connect

`ios/app-store/README.md` has the upload workflow.

- [ ] Mac (Apple silicon) and Apple Vision Pro availability is off. Calls cannot ring in an iPhone app on a Mac, and a Mac with a VoIP token would take each ring and fail ([calling decisions](../features/calling.md#not-built)).
- [ ] Before pressing Release, update `hero`, `contact`, `privacy.description`, and the launch and encryption answers in `faq.items` in both `marketing/src/lib/i18n/dictionaries/marketing.*.ts` files. `privacy.description` and the encryption answer say what Paeonia will do at launch. Switch the launch email buttons to `https://apps.apple.com/us/app/paeonia/id6779833892` and deploy the site. Version 1.0.0 uses Manual Release because the App Store listing links to paeonia.no while it still offers launch notifications.

## TestFlight

There is no external beta. Internal TestFlight builds go straight to App Review once these pass.

- [ ] Crash reports are monitored.

## Skipped by the developer

The developer decided on 2026-11-19, 2026-11-27 and 2026-11-29 not to run these device checks before the MVP release. They stay listed so nobody mistakes them for passed.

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
