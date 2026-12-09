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

## Before launch

- [ ] `scripts/local-backend` stops copying the hosted data. Seed local backends with the test couple only, so real couples' content never lands on a development machine.
- [ ] Measure mixed traffic from several couples with realistic histories and devices on `one-s`, to set a capacity budget and find the next bottleneck.

## App Store Connect

`ios/app-store/README.md` has the upload workflow.

- [ ] After approval, run `bun ios/Scripts/revoke-review-codes.mjs`. Version 1.0.0 (build 20261207.2259) went to review on 2026-12-07 with both subscriptions, their group, the streak restore and the retention message. App Review information has "Sign-in required" off: reviewers sign in with their own account and a code from the notes.
- [ ] Mac (Apple silicon) and Apple Vision Pro availability is off. Calls cannot ring in an iPhone app on a Mac, and a Mac with a VoIP token would take each ring and fail ([calling decisions](../features/calling.md#not-built)).
- [ ] paeonia.no points to the App Store just before pressing Release. The home page still says "Launching soon", its buttons link to a launch email, and its first FAQ answer says Paeonia launches soon (`hero`, `contact`, `faq.description` and the first of `faq.items` in `marketing/src/lib/i18n/dictionaries/marketing.*.ts`). The listing's marketing URL opens that page, which is why 1.0.0 is on Manual Release: an automatic release would send people to a waitlist. Switch the buttons to `https://apps.apple.com/us/app/paeonia/id6779833892`, rewrite that FAQ answer, deploy the site, then release.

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

Not planned unless the product decision changes: AI, public profiles, searchable users, multiple couples, a prompt marketplace, advanced photo editing, Android, a web companion app, a public social feed, ads, an external media scanning vendor, and end-to-end encryption.
