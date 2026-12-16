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

- [ ] Have someone new to the build [rehearse the review](app-review-recording.md) on one clean iPhone. Verify the first sample opens in under a minute without help, the separate purchase works and the video timestamps match the attached cut.
- [ ] Run the [review plan](app-review-recording.md#upload-and-submit) for the attached build. Confirm the notes, login and recording match in ASC and Alex is ready for this reviewer. Submit through the same command only when authorized.

## First encrypted candidate

- [ ] Keep 1.0.0 build 20261207.2259 on manual hold and leave its submission and review codes alone. The encrypted candidate needs its own [review walkthrough and encryption declaration](encrypted-review.md), verified without access to a real couple’s keys. Keep its public version open.
- [ ] Complete the [encryption checks](../backend/encryption-checks.md) at the signed candidate commit, including device and extension checks, direct and relayed calls, delayed iCloud Keychain sync across devices, recovery without iCloud, loss, removal, new pairing and departure. The historical MVP deferrals below do not establish any of these properties.
- [ ] Rehearse the [cutover and recovery](../backend/operations.md#bringing-up-encrypted-accounts), verify the retirement day, account for readable historical copies and close the legacy write path before publication.
- [ ] By the first day without streak rest, correct the English and Bokmål privacy notices even if the new terms come later. Remove the promise that location matches let the streak rest. Older versions can still record days within 1 km for meeting letters. Keep the 45-day retention disclosure.
- [ ] Describe encryption as a launch plan until people can install the encrypted build. Review the [English](../privacy/encrypted-notices-en.md) and [Bokmål](../privacy/encrypted-notices-nb.md) drafts together. Give any required advance notice. Change the two published versions and the [date recorded at sign-in](../../backend/convex/lib/terms.ts) together when the new terms take effect. Enrollment does not imply acceptance.
- [ ] Match the [technical draft](../backend/encryption.md), bilingual policies, terms date, support instructions, screenshots and privacy labels to the tested binary. Record scope, limitations and distribution evidence before making a public claim. The code has had no outside review, so never say it was audited or independently reviewed.

## Before launch

- [ ] Verify the homepage's encryption summary and FAQ against the first public build. Update the privacy policy and terms in both languages before changing the launch copy to describe encryption as available.
- [ ] Measure mixed traffic from several couples with realistic histories and devices on `down-south`, to set a capacity budget and find the next bottleneck.

## App Store Connect

`ios/app-store/README.md` has the upload workflow.

- [ ] Retire old review codes only once that review has ended and the developer has authorized the transition. The held build went to review on 2026-12-07 with both subscriptions, their group, the streak restore and the retention message. Reviewers sign in with their own account and a code from the notes.
- [ ] Mac (Apple silicon) and Apple Vision Pro availability is off. Calls cannot ring in an iPhone app on a Mac, and a Mac with a VoIP token would take each ring and fail ([calling decisions](../features/calling.md#not-built)).
- [ ] Before pressing Release, update `hero`, `contact` and the first answer in `faq.items` in both `marketing/src/lib/i18n/dictionaries/marketing.*.ts` files. Switch the launch email buttons to `https://apps.apple.com/us/app/paeonia/id6779833892` and deploy the site. Version 1.0.0 uses Manual Release because the App Store listing links to paeonia.no while it still offers launch notifications.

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
