# Privacy and data export

"Download my data" (More tab, Privacy and safety) answers the right of access (GDPR Art. 15) and portability (Art. 20) in the app. It is free, needs no email, and works without a subscription and for a banned account. The old manual `access` and `export` privacy requests are gone. Correction and deletion remain requests.

## The scope rule

**Your own content plus the shared context, never your partner's content.**

- **Yours.** Everything the person wrote, uploaded, chose or set, in every relationship that still has stored data.
- **Shared.** What the couple holds as one object (the relationship, memories, countdowns, visits, streaks, chat threads, game boards and results). Included only while the person is in the relationship, because after it ends the app hides it from them too.
- **Your partner's.** Never included. Where a row mixes both, the export keeps the person's part (`select`). A hidden game secret stays out until the app itself would show it.
- **Reports about the person** are left out. Art. 15(4) protects the reporter. For the same reason, why a relationship ended and the report behind a moderated row are left off, because either can show the person that their partner blocked or reported them. A partner's block or report reads as a leave in the person's own `relationship_sync_events`.

Why. Art. 15(4) and Art. 20(4) say the copy must not harm others, and Art. 20 covers data the person provided. A partner's message, photo or location is the partner's personal data, and handing it over would also bypass the app's own rules, such as hiding an answer until both have answered. "Yours plus shared" needs no per-row visibility checks, so the export cannot leak what the app would not show.

`backend/convex/lib/dataExportRegistry.ts` applies the rule per table, and each entry's `about` text says what it holds. The privacy policy ("Your choices and rights") and the export README (`lib/dataExportReadme.ts`) say the same, so change the three together.

What the export cannot hold, and the README says so: usage statistics at PostHog (the person writes to contact@paeonia.no), and sign-in details at Apple, Google and Clerk. Paeonia's database stores no email address.

## Design decisions

- A download is a background job, not one call, because years of photos fit in neither one transaction nor one action. It is never made at request time, lives three days, and a failure leaves no files behind.
- A link's signature is its only credential, so it works for its hour without an auth header, and an expired or deleted download answers 404.
- A file that vanished from storage before the build is skipped and counted, and the README says how many.
- If the host ever caps HTTP action responses, lower `PAEONIA_EXPORT_PART_LIMIT_BYTES` below the cap.

## Together days and the partner's status

These are privacy decisions the export, the policy and the DPIA rest on. The code in `lib/together.ts`, `lib/letters.ts` and `memberStatus.ts` holds the exact rules.

- `together_days` holds dates only, never a place. A date is stored when two recent, precise fixes put the phones less than 1000 m apart. The server keeps no other location history. Each date goes after 45 days, and all of them when the relationship ends or account deletion begins. Turning sharing off keeps the stored dates, because a day that ended must not change what the streak counted.
- The server cannot check that a fix is real. Made-up coordinates near the partner can make a together day, which only rests the streak and some reminders and reveals nothing about the partner. A letter for the next meeting needs a fix from the author's own phone, or a visit planned at least 20 hours ahead, so the recipient cannot bring it on alone without the author seeing the visit first.
- The battery and weather a person shares are one row per person, overwritten by each report. The server looks the weather up at the person's last shared position, rounded to about a kilometre, only while both share their location and neither paused it. Weather is never a place, and a pause or turning sharing off deletes it. Turning off "Share my battery" deletes the battery. The row also holds when the person last left the app, which the partner sees only while both show when they are here, and which either of them changing "Show when I'm here" deletes. The row goes when the relationship ends or account deletion begins.
