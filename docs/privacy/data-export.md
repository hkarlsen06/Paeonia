# Data export and privacy decisions

"Download my data" (You tab, Privacy and safety) answers the right of access (GDPR Art. 15) and portability (Art. 20) in the app. Correction and deletion remain requests.

## The scope rule

**Your own content plus the shared context, never your partner's content.**

- **Yours.** Everything the person wrote, uploaded, chose or set, in every relationship that still has stored data.
- **Shared.** What the couple holds as one object (the relationship, memories, countdowns, visits, streaks, chat threads, game boards and results). Included only while the person is in the relationship, because after it ends the app hides it from them too.
- **Your partner's.** Never included. Where a row mixes both, the export keeps the person's part (`select`). A hidden game secret stays out until the app itself would show it.
- **Reports about the person** are left out. Art. 15(4) protects the reporter. For the same reason, why a relationship ended and the report behind a moderated row are left off, because either can show the person that their partner blocked or reported them. A partner's block or report reads as a leave in the person's own `relationship_sync_events`.

Why. Art. 15(4) and Art. 20(4) say the copy must not harm others, and Art. 20 covers data the person provided. A partner's message, photo or location is the partner's personal data, and handing it over would also bypass the app's own rules, such as hiding an answer until both have answered. "Yours plus shared" needs no per-row visibility checks, so the export cannot leak what the app would not show.

`backend/convex/lib/dataExportRegistry.ts` applies the rule per table, and each entry's `about` text says what it holds. The privacy policy ("Your choices and rights") and the export README (`lib/dataExportReadme.ts`) say the same, so change the three together.

## Encrypted accounts

- The server applies the rule before anything leaves it, then sends the phone the requester's signed records, the encrypted files and only the wrapped keys the requester may open, with the readable account data (`lib/dataExportProtection.ts`, `lib/dataExportScope.ts`, `lib/dataExportTransport.ts`). Each sealed field names its author. The server sends a partner's field only where it is shared, such as a revealed Consensio spot, so the phone never filters out what it should not have.
- The phone checks and decrypts the package and writes the readable ZIP itself (`ios/PaeoniaApp/Features/PrivacySafety/DataExport/`). The server's encrypted package goes after three days. Assembly uses a temporary private workspace on the phone. A saved or shared copy can outlive account deletion and opens without the app.
- Each affected row lists its `unavailable_fields`. The first ZIP summarizes them in `unavailable.json`. For `missing_key`, a previously approved device, a synchronized secret or a qualifying shared-history grant may help. The server marks older content awaiting migration or in an unsupported format as `older_format` and sends none of its readable text. The phone marks an individual field or file it cannot authenticate as `verification_failed` and omits it. A mismatch in the package, row scope or file digest stops the download.
- The phone also stops at a sealed value in a field it doesn't know. A new sealed field in an exported table must therefore not reach a released app with its `p1.` prefix. What stands on an "Open when" envelope goes out as `locked_occasion` without the prefix. Version 1.0.2 restores and opens it. An older app copies it as it is, and the README says to update and download again.
- A request by email goes by hand. The operator can read the account data, support data and the `older_format` rows the server still holds readable, and nothing encrypted. Where no device of the person can open something, Paeonia has no other copy. Never ask a person for a key. Article 15 can reach data about the person that the partner wrote, so the "never your partner's content" rule is the self-service default. A manual request still needs its own review under Art. 15(4).

## Together days and the partner's status

These are privacy decisions the export, the policy and the DPIA rest on. The code in `lib/together.ts`, `lib/letters.ts` and `memberStatus.ts` holds the exact rules.

- For encrypted accounts the server keeps only each person's latest encrypted location. A pause leaves the last pin on the partner's map. Turning sharing off removes it. The phones calculate distance. They add no location matches to `together_days`. Older dates and visit dates still expire after 45 days or when the relationship ends or account deletion starts. Meeting in person no longer pauses the streak.
- A next-meeting letter can arrive when the author's approved phone confirms that the latest shared positions are less than 1 km apart. Both people must share without a pause. The server checks the signatures and times. It learns that the phones were reported close, but cannot verify the GPS readings. The recipient alone cannot trigger delivery. A visit planned at least 20 hours ahead can still deliver the letter while the author is offline.
- Each encrypted battery report replaces the last one. Turning off "Share my battery" deletes it. While both partners share and the viewer has not paused, the viewer's phone sends Apple WeatherKit the partner's position rounded to two decimal places. Paeonia's server stores no weather for encrypted accounts. It can infer busy times from the notification schedule. The last time someone left the app is visible only while both share their presence. Changing that choice clears the time. The status row goes when the relationship ends or account deletion starts.
