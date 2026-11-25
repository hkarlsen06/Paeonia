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

## Source Documents

- Implementation owners: `docs/implementation-map.md`
- Backend rules and contracts: the `paeonia-backend` skill (`.agents/skills/paeonia-backend/`). Server access: `backend/docs/hosted-deployment.md`
- Current data model: `backend/convex/schema.ts`
- Marketing/app contract: `docs/marketing-app-contract.md`
- Design and copy rules: `docs/phase-2-design/`
- Question authoring rules: `.agents/skills/paeonia-questions/`
- GDPR paperwork for the controller to sign (impact assessment, record of processing, breach routine): `docs/legal/`

## Release Blockers

These block TestFlight/App Review until resolved.

- [ ] The controller signs the latest version of `docs/legal/dpia.md`, the way version 2 was signed, after the last change to what Paeonia processes. A new feature that handles personal data adds a version (version 3 on 2026-11-22 added the weather, the battery and the widget photo), so sign the final one before submission rather than each one as it comes.
- [ ] App Review can access a paired demo state without needing two reviewer-controlled devices. On 2026-11-17 three demo partners (`review1-3@hkarlsen06.dev`, slots Alex, Sam, Nora) were registered on production, and a minted code paired a fresh email account on the developer's iPad with Alex and showed the paywall, as the review notes describe. Since 2026-11-23 a redeemed couple also holds the partner's content: the widget drawing, today's answer, memories with photos, countdowns, a letter, an unread chat and games waiting for the reviewer (`backend/convex/reviewDemo.ts`). The mint script uploads and stages the files for it, and that upload has not run against production yet. Before submission, deploy the backend, mint fresh codes (`bun run review-codes:mint`), redeem one on a spare account to check the content after the sandbox purchase, and paste the notes into App Store Connect.
- [x] Paeonia rings when it starts before the first unlock after a restart. On 2026-11-23 the developer's iPhone did not ring: it crashed twice in `PaeoniaApp.init`, where `RootViewModel` opened `PaeoniaLocalStore.shared` and the store's `fatalError` stopped the app before PushKit and the call UI existed. Since then the app builds its root only once the store can open (`PaeoniaLocalStore.isReadable`, `LaunchedRoot` in `PaeoniaApp.swift`), at launch or at the unlock. Checked on the iPhone the same day with build 20261123.1919: called right after a restart, it rang once it reached APNs and left no crash report. Answering on the locked phone failed as the calling plan says, because the sign-in cannot be read yet, and the caller kept ringing. After the unlock, the first Answer connected. To check it again, restart a phone with a passcode, leave it locked, call it, and look for crash reports with `xcrun devicectl device info files --device <udid> --domain-type systemCrashLogs`.

## Repository And Build Hygiene

- [ ] Worktree is clean before release candidate tagging. Do this when tagging.
- [ ] Local branch is pushed intentionally before remote deployment. Do this when tagging. Local `main` was ahead of `origin/main` on 2026-10-24.

## Verification Commands

Run these before a release candidate and record any skipped one with the reason: `swiftlint --quiet`, `./scripts/xcode-build-agent.sh --json`, `./scripts/xcode-test-agent.sh --json`, `bun run build`, and `npm run typecheck` and `npm test` in `backend/` on the Node version in `.node-version`.

## iOS App Configuration

- [ ] Widget target is embedded and visible in a release build. Needs a device. It is embedded (`project.pbxproj`) with 12 widgets in `PaeoniaWidgetBundle`. Check in a TestFlight build.

## Authentication And Onboarding


## Streaks

- [ ] Broken streak state is understandable. Needs a device.

## Lock Screen Widgets

- [ ] Days together, Next countdown, Their time, Distance apart, Streak, Today's question, and Your move can each be added to the Lock Screen. Needs a device.
- [ ] The countdown title stays hidden while the phone is locked and shows after Face ID. Needs a device. The view uses `.privacySensitive()`.
- [ ] A partner's answer, game move, countdown change, or start date change updates the other phone's widgets while Paeonia is closed. Needs a device. The server side is tested (`widget.test.ts`).

## Home Screen Widgets

- [ ] Days together (small, medium), Countdown (small, medium), Streak (small), Today's question (small, medium) and the drawing widget in its new medium size can each be added to the Home Screen. Needs a device.
- [ ] Countdown titles stay hidden on a locked phone (StandBy). Needs a device.

## Countdown And Relationship Milestones

- [ ] A date reminder arrives at 09:00 local, opens the dates timeline, and arrives once per device. Needs a device. The time and dedupe are tested (`dateReminders.test.ts`).

## Partner Location

- [ ] On a real device: allow Always, close the app, move about 1 km, and confirm the partner sees the new location.
- [ ] On a real device: choose "Keep Only While Using" at the iOS question and confirm the "Choose Always in Settings" note appears.
- [ ] On a real device: pause for 1 hour with updates while closed on, close the app, wait for the pause to end, and confirm the partner sees the new location without opening the app.

## Notifications

- [ ] App still works if notifications are never enabled. Needs a device.

## Settings, Privacy, And Account Controls

- [ ] User can download all their data in the app (GDPR Art. 15 and 20): JSON files, original photos, voice messages and drawings, a README with the Art. 15 information, a push when it is ready, links that expire. Built on the backend and in the app, see `docs/privacy-and-data-export.md`. On 2026-11-17 a device download worked end to end with one 231 kB zip: the ready push, the share sheet, the README, and no partner content. Still needs a download with real photos and voice messages that splits into several zip files.

- [ ] one.com has confirmed in writing that its processing agreement covers order 10668058. The agreement (one.com/en/legal/dpa, 17 June 2025) applies with its terms but speaks of customers in the EU. Needs the developer to write to one.com support. Keep the answer with the signed PostHog agreement.
- [ ] Advanced Data Protection is on for the developer's Apple Account. The key that decrypts the offsite backups sits on the Mac in a folder iCloud Drive syncs, and without it Apple can read that key. Needs the developer, under Settings, their name, iCloud.

## Offline-First And Sync

- [ ] Slow network states are understandable. Needs a device.

## Convex Backend

Production is self-hosted Convex on `one-s` (see `backend/docs/hosted-deployment.md`). The earlier Supabase checks (migrations, RLS, pgTAP, advisors, Edge Functions, Storage buckets) no longer apply.

- [ ] Synced question versions are immutable again, and the catalog sync no longer moves handed-out daily questions onto the newest version, so answers keep the wording they were written for. Just before launch, remove the three `ponytail:` steps in `backend/convex/catalog.ts`: `compareCatalog` reports a changed wording or answer kind of a synced version as an error again, `applyQuestion` stops patching them in place, and the loop that moves daily question instances goes. Then restore the versioning rule in step 4 of `.agents/skills/paeonia-questions/SKILL.md`.
- [ ] `scripts/local-backend` no longer copies the data of `api.paeonia.no`. Today its first run and `--reseed` import every table and stored file of the hosted deployment into the worktree, which is fine while that is test data. Remove the import just before launch, so real couples' content never lands on a development machine, and seed local backends with the test couple only.
- [ ] A queued push reaches a real device as a widget update. Needs a device with a Paeonia widget on the Home Screen. Alerts reached both devices on 2026-11-17.

## Localization And Copy


## Accessibility And Device QA

- [ ] Latest supported iOS version pass.

## Manual Happy Path QA

Run these on real devices where possible.

- [ ] One user answers a question the partner answered on an earlier day -> reveal works.
- [ ] User enables location; map waits for partner.
- [ ] Partner enables location; distance/location appears.
- [ ] User disables location; map hides or updates as expected.

## Failure Mode QA

- [ ] No network during location update.
- [ ] StoreKit product loading fails.
- [ ] Purchase fails.
- [ ] Media upload fails.
- [ ] Voice recording permission denied.
- [ ] Camera/photo permission denied.
- [ ] Location permission denied.

## App Store Connect

The text metadata lives in `ios/Scripts/appstore-metadata-source.json`, and `ios/Scripts/generate-appstore-metadata.mjs` writes native ASC JSON to `ios/app-store/metadata/`. The upload workflow is in `ios/app-store/README.md`.

- [ ] App Review notes are pasted into App Store Connect. `ios/Scripts/mint-review-codes.mjs` prints them from `ios/Scripts/app-review-notes.txt` with fresh review codes.
- [ ] In-app purchases submitted with the build.
- [ ] Mac (Apple silicon) and Apple Vision Pro availability is off for the iPhone and iPad app. Calls cannot ring in an iPhone app on a Mac, and a Mac with a VoIP token would take each ring and fail ([calling suite plan](calling-suite-plan.md#8-apple-watch-carplay-and-the-mac)). Needs the developer, under Pricing and Availability.
- [ ] Version 1.0 is set to Manual Release in App Store Connect, and paeonia.no points to the App Store just before pressing Release. The home page still says "Launching soon", its buttons link to a launch email, and its first FAQ answer says Paeonia launches soon (`hero`, `contact`, `faq.description` and the first of `faq.items` in `marketing/src/lib/i18n/dictionaries/marketing.*.ts`). The App Store listing's marketing URL opens that page, so an automatic release after an overnight approval would send people to a waitlist. Switch the buttons to the App Store link (`https://apps.apple.com/us/app/paeonia/id6779833892`, which `/join` uses), rewrite that FAQ answer, deploy the site, then release.

## App Store Screenshots

The proposed v1 iPhone and iPad sets are in `ios/ASConnectScreenshots/1.0.0/3d/` (git-ignored), in English and Norwegian. They were uploaded to version 1.0.0 in App Store Connect on 2026-10-25 with `bundle exec fastlane ios upload_screenshots`. The scripts that make it are listed in the `paeonia-app-store` skill (`.agents/skills/paeonia-app-store/SKILL.md`).

- [ ] Screenshots match final app icon, colors, and layout. Recapture before submission if the UI changes. The scripts rerun the whole set.

## TestFlight

There is no external beta. Internal TestFlight builds go straight to App Review once these pass. Build 20261119.0759 was uploaded on 2026-11-19.

- [ ] Feedback collection path exists.
- [ ] Crash reports are monitored.

## After launch

These do not block 1.0. Each is a known gap or a recurring duty from the GDPR review on 2026-11-21.

- [ ] Move support@ and contact@paeonia.no off iCloud Mail, which has no processing agreement. The policy says the mail is in iCloud Mail, so update it in the same change. The free options are Cloudflare Email Routing with an Email Worker that stores mail in Paeonia's own backend (no new company, but replying to any address needs Workers Paid), or Zoho Mail's free plan on zoho.eu, whose processing agreement may not cover the free plan.
- [ ] Delete support mail 12 months after a conversation ended, as the privacy policy promises. Mail that is a privacy request stays as long as the record of that request. Until the mail moves, this is a manual job in iCloud Mail.
- [ ] Register Paeonia as an enkeltpersonforetak. Datatilsynet's breach form in Altinn needs an organisation number, so until then `docs/legal/breach-routine.md` reports by email or post. Update the routine once it exists.
- [ ] A phone whose account was deleted on another phone clears itself at launch or within 15 minutes, but one that stays closed longer keeps the data until someone signs in on it. Closing that needs a durable signal from the server, such as a table of devices still to clear. `docs/legal/dpia.md` describes the gap.
- [ ] Account deletion reads every media asset the person owns in its first mutation (`begin_account_deletion` in `backend/convex/accountDeletion.ts`). Convex caps the documents one mutation reads, so an account with tens of thousands of uploads could not start deletion. Move that scan into a paged job, like `purge_push_history`, before any account gets near the cap.
- [ ] Give Tidex the same fixes: database files readable by root only, the nightly sweep of deleted files and search pieces left in R2 (`/srv/backup/prune-r2-orphans.py`), and container logs in journald so they go after 30 days.
- [ ] Review `docs/legal/dpia.md` once a year, and check again then that Clerk, PostHog and Cloudflare are still on the EU-US Data Privacy Framework list.

## Skipped by the developer

The developer decided on 2026-11-19 not to run these device checks before the MVP release. They stay listed so nobody mistakes them for passed.

- Sign in with Apple with Hide My Email. Apple offers the choice only the first time an Apple ID signs in to the app, and the developer's Apple ID already has. Nothing in the app reads the email address.
- Small iPhone layout pass at 375 points wide (iPhone SE, 375 by 667). The shared simulator pool has no phone this narrow, so it needs a device or an approved temporary simulator. The closed iPhone Duo (466 by 678) passed at Large and AX5, as [the accessibility report](accessibility-report.md#release-checklist-checks-november-2026) records.
- Video call on a real iPhone Duo, unfolded and closed, held upright and on its side. Needs a device. The call must stand upright on both phones and use the camera beside the screen in use. The open question in [the calling plan](calling-plan.md#open-questions) says what the simulator showed.
- Minimum supported iOS version pass.
- Complete the device-specific release gate in [the accessibility report](accessibility-report.md), including real VoiceOver and Voice Control journeys. A smoke check or automated audit does not close this gate.
- Daily answer composer camera on a device. The simulator has no camera, so its button never shows there. Take a photo answer with the camera, and refuse camera access once to see that the composer still offers the photo library.

## Explicit Non-MVP Items

These should not delay 1.0 unless the product decision changes.

- AI
- public profiles
- searchable users
- multiple couples
- prompt marketplace
- advanced photo editing
- Android
- web companion app
- public social feed
- ads
- external media scanning vendor
- custom admin/moderation UI
- end-to-end encryption
