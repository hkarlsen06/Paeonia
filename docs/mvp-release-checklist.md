# Paeonia MVP release checklist

What must be true before Paeonia ships. Only open items are listed, and finished items are deleted. Each open item says why it is open: it needs a device or a person, lives in App Store Connect, or is a gap in the source. A passing source or test item does not replace the device runs in Manual Happy Path QA and Failure Mode QA.

## Shipping Standard

Paeonia is ready for MVP when:

- a real couple can sign in, pay, pair, use the core features, and recover from ordinary failures without developer help
- one partner can pay and both partners receive access through server-enforced entitlement
- private relationship content is protected by explicit server-side access checks, signed media URLs, local cache clearing, and relationship access-loss handling
- App Review can verify the app without needing two physical devices
- every public claim, screenshot, legal page, and privacy label matches the shipped build
- no reachable surface contains test, placeholder, or "not ready" language

## Release Blockers

These block TestFlight/App Review until resolved.

- [ ] The controller signs the latest version of `docs/legal/dpia.md`, the way version 2 was signed, after the last change to what Paeonia processes. A new feature that handles personal data adds a version (version 3 on 2026-11-22 added the weather, the battery and the widget photo), so sign the final one before submission rather than each one as it comes.
- [ ] App Review can access a paired demo state without needing two reviewer-controlled devices. Three demo partners (`review1-3@hkarlsen06.dev`, slots Alex, Sam, Nora) are registered on the hosted backend, and a redeemed code was checked on 2026-11-17. Since 2026-11-23 a redeemed couple also holds the partner's content (`backend/convex/reviewDemo.ts`). The mint script uploads and stages its files, and that upload has not run against the hosted backend yet. Before submission, deploy the backend, mint fresh codes (`bun run review-codes:mint`), redeem one on a spare account to check the content after the sandbox purchase, and paste the notes into App Store Connect.

## Release candidate

- [ ] Worktree is clean and local `main` is pushed intentionally before tagging.
- [ ] Run `swiftlint --quiet`, `./scripts/xcode-build-agent.sh --json`, `./scripts/xcode-test-agent.sh --json`, `bun run build`, and `npm run typecheck` and `npm test` in `backend/`. Record any skipped one with the reason.

## Device checks

Each needs a real device.

- [ ] The widget extension is embedded and its widgets show in a TestFlight build.
- [ ] Broken streak state is understandable.
- [ ] Each Lock Screen widget in `PaeoniaWidgetBundle` can be added: Days together, Next countdown, Their time, Distance apart, Streak, Today's question, Your move, Their battery and Their weather.
- [ ] Each Home Screen widget can be added in each of its sizes: the drawing widget, the photo widget, Days together, Countdown, Streak, Today's question and Right now.
- [ ] Countdown titles stay hidden on a locked phone, on the Lock Screen and in StandBy, and show after Face ID (`.privacySensitive()`).
- [ ] A partner's answer, game move, countdown change or start date change updates the other phone's widgets while Paeonia is closed. The server side is tested (`widget.test.ts`). A queued push reached both devices as an alert on 2026-11-17, not yet as a widget update.
- [ ] A date reminder arrives at 09:00 local, opens the dates timeline, and arrives once per device. Time and dedupe are tested (`dateReminders.test.ts`).
- [ ] Partner location: allow Always, close the app, move about 1 km, and the partner sees the new location.
- [ ] Partner location: "Keep Only While Using" at the iOS question shows the "Choose Always in Settings" note.
- [ ] Partner location: pause for 1 hour with updates while closed on, close the app, wait for the pause to end, and the partner sees the new location without opening the app.
- [ ] The app works if notifications are never enabled.
- [ ] Slow network states are understandable.
- [ ] Latest supported iOS version pass.
- [ ] "Download my data" with real photos and voice messages that splits into several zip files. A one-zip download worked end to end on 2026-11-17.

## Manual Happy Path QA

- [ ] One user answers a question the partner answered on an earlier day, and the reveal works.
- [ ] User enables location, and the map waits for the partner.
- [ ] Partner enables location, and distance and location appear.
- [ ] User disables location, and the map hides or updates as expected.

## Failure Mode QA

- [ ] No network during location update.
- [ ] StoreKit product loading fails.
- [ ] Purchase fails.
- [ ] Media upload fails.
- [ ] Voice recording permission denied.
- [ ] Camera or photo permission denied.
- [ ] Location permission denied.

## Needs the developer

- [ ] one.com confirms in writing that its processing agreement covers order 10668058. The agreement (one.com/en/legal/dpa, 17 June 2025) speaks of customers in the EU. Keep the answer with the signed PostHog agreement.
- [ ] Advanced Data Protection is on for the developer's Apple Account. The key that decrypts the offsite backups sits in a folder iCloud Drive syncs.

## Just before launch

- [ ] Make synced question versions immutable again: remove the three `ponytail:` steps in `backend/convex/catalog.ts`, then restore the versioning rule in step 4 of `.agents/skills/paeonia-questions/SKILL.md`.
- [ ] `scripts/local-backend` stops copying the hosted data. Seed local backends with the test couple only, so real couples' content never lands on a development machine.

## App Store Connect

`ios/app-store/README.md` has the upload workflow.

- [ ] App Review notes are pasted into App Store Connect (`ios/Scripts/mint-review-codes.mjs` prints them with fresh codes).
- [ ] In-app purchases submitted with the build.
- [ ] Mac (Apple silicon) and Apple Vision Pro availability is off. Calls cannot ring in an iPhone app on a Mac, and a Mac with a VoIP token would take each ring and fail ([calling decisions](calling-plan.md#not-built)).
- [ ] Version 1.0 is set to Manual Release, and paeonia.no points to the App Store just before pressing Release. The home page still says "Launching soon", its buttons link to a launch email, and its first FAQ answer says Paeonia launches soon (`hero`, `contact`, `faq.description` and the first of `faq.items` in `marketing/src/lib/i18n/dictionaries/marketing.*.ts`). The listing's marketing URL opens that page, so an automatic release after an overnight approval would send people to a waitlist. Switch the buttons to `https://apps.apple.com/us/app/paeonia/id6779833892`, rewrite that FAQ answer, deploy the site, then release.
- [ ] Screenshots match the final app icon, colors and layout. Recapture before submission if the UI changes.

## TestFlight

There is no external beta. Internal TestFlight builds go straight to App Review once these pass.

- [ ] Feedback collection path exists.
- [ ] Crash reports are monitored.

## After launch

These do not block 1.0. Each is a known gap or a recurring duty from the GDPR review on 2026-11-21.

- [ ] Move support@ and contact@paeonia.no off iCloud Mail, which has no processing agreement, and update the policy in the same change. Options: Cloudflare Email Routing with an Email Worker that stores mail in Paeonia's backend (replying needs Workers Paid), or Zoho Mail's free plan on zoho.eu, whose agreement may not cover the free plan.
- [ ] Delete support mail 12 months after a conversation ended, as the policy promises. A privacy request's mail stays as long as that request's record.
- [ ] Register Paeonia as an enkeltpersonforetak, then switch `docs/legal/breach-routine.md` to Datatilsynet's Altinn form.
- [ ] A phone whose account was deleted on another phone and stays closed longer than 15 minutes keeps its data until someone signs in on it. Closing that needs a durable server signal. `docs/legal/dpia.md` describes the gap.
- [ ] `begin_account_deletion` (`backend/convex/accountDeletion.ts`) reads every media asset the person owns in one mutation. Move that scan into a paged job, like `purge_push_history`, before any account nears Convex's read cap.
- [ ] Give Tidex the same server fixes: root-only database files, the nightly R2 orphan sweep (`/srv/backup/prune-r2-orphans.py`), and container logs in journald.
- [ ] Review `docs/legal/dpia.md` once a year, and check that Clerk, PostHog and Cloudflare are still on the EU-US Data Privacy Framework list.

## Skipped by the developer

The developer decided on 2026-11-19 not to run these device checks before the MVP release. They stay listed so nobody mistakes them for passed.

- Sign in with Apple with Hide My Email. Apple offers it only on an Apple ID's first sign-in to the app. Nothing in the app reads the email address.
- Small iPhone layout pass at 375 points wide. The closed iPhone Duo passed at Large and AX5 ([accessibility report](accessibility-report.md#november-2026-checks)).
- Video call on a real iPhone Duo, unfolded and closed, upright and on its side ([calling plan](calling-plan.md#open-questions)).
- Minimum supported iOS version pass.
- The device release gate in [the accessibility report](accessibility-report.md), including real VoiceOver and Voice Control journeys.
- Daily answer composer camera on a device, including refusing camera access once.

## Explicit Non-MVP Items

These should not delay 1.0 unless the product decision changes: AI, public profiles, searchable users, multiple couples, a prompt marketplace, advanced photo editing, Android, a web companion app, a public social feed, ads, an external media scanning vendor, and end-to-end encryption.
