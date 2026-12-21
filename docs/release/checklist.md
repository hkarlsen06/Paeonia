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

- [ ] Have someone new to the build [rehearse the review](app-review-recording.md) on one clean iPhone. With nobody available, a fresh agent given only the notes and the video drives it. Verify the first sample opens in under five minutes without help, the separate purchase works and the video timestamps match the attached cut.
- [ ] Run the [review plan](app-review-recording.md#upload-and-submit) for the attached build. Confirm the notes, login and recording match in ASC and Alex is ready for this reviewer. Submit through the same command only when authorized.

## Before launch

- [ ] Keep France off sale. The current build declares `ITSAppUsesNonExemptEncryption` as `NO`. Before enabling France, complete the ANSSI declaration and check the App Store Connect compliance code.
- [ ] Finish the [encryption checks](../backend/encryption-checks.md) on build 20261219.1323. Verify delayed iCloud Keychain delivery, offline sends after device removal and pairing again after leaving. Check a production widget refresh on the receiving Home Screen. APNs acceptance alone cannot show the widget changed. Keep claims limited to the tested content. There has been no independent audit.
- [ ] Have the controller review and sign [the updated assessment](../privacy/dpia.md) and confirm the EU trader declaration for a subscription app.
- [ ] Confirm the Apple agreements stay active across the December renewal. At release, verify the public product page opens from both versions of the website and that an installation from the App Store can load the offers.

### Usability check and open decisions

Usability check. Ask five couples, including people pairing at a distance and using VoiceOver or large text, to explain who can read a photo, identify an unexpected approval, recover without the old phone, and point out what support sees. Observe an incorrect code and a delayed Keychain result. Use synthetic content only. No one should approve the wrong request, send a code to support, or think a backup is confirmed. Require at least four of five couples to complete each normal flow unaided. Fix critical misunderstandings even if the rest finish. This is a proposed study. No participants have been contacted.

Open decisions for Hjalmar:

- Should the full line appear in introductory material? Test it beside the shorter “Built for two” outside the setup flow.
- Can a couple find both the device list and **Report** quickly on You? Test both tasks without telling them which row to choose.
- How often do couples need help checking the connection? Test a scan in person and reading the shared code aloud on a call to a known number.
- What source and build evidence can be made public? I favor a scoped technical note and release records before offering a stronger verification claim.

## App Store Connect

Keep Apple silicon Mac and Vision Pro availability off. A Mac with a VoIP token can take a ring and fail to present it ([calling decisions](../features/calling.md#not-built)). Use [the App Review workflow](../../ios/app-store/README.md) and fresh demo access for the next submission.

## Launch monitoring

Check crash reports, the [operator inbox and watchdog](../backend/operations.md#watchdog-and-security-alerts) and the support mailbox daily. PostHog only covers opt-in diagnostics. Check Apple's crash reports separately.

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
