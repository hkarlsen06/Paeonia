---
name: paeonia-copy
description: Paeonia's writing and localization rules. Use before writing or editing any text a person reads (app, widgets, notifications, site), String Catalog entries, docs, comments or release notes.
---

# Paeonia copy

Apply the `unslop` skill to all prose you write or edit, including docs, comments, release notes and user-facing copy.

## Voice

Paeonia's copy is warm, direct, calm and concise. It is never clingy, cutesy, guilt-driven, corporate, sarcastic or performatively romantic.

- An ordinary 16-year-old must understand every user-facing sentence without knowing anything about software.
- Say partner, relationship, private space, memory, check-in, drawing, milestone and invite. Avoid match, follower, feed, post, public profile, audience and viral.
- No fake urgency, and no streak wording that punishes. Make destructive and privacy-sensitive actions explicit.
- Never show internal terms such as sync, entitlement, queue, payload, JWT, RLS, cron, backend, migration or tombstone. Say what the person can see instead: "You no longer have access to this relationship." instead of "Entitlement removed."
- Routine saves and queued uploads show no message. The content stays visible and sends by itself.
- An error says what happened and what the person can do next.
- A full-screen failure uses `PaeoniaLoadFailureView`, which adds `PaeoniaSupportLink` so the person has somewhere to go.
- The paywall is firm but transparent: "One subscription unlocks Paeonia for both of you", never "Your relationship deserves this".

## Push notifications

The copy is in `backend/convex/lib/notificationCopy.ts`.

- Only the subscription notices name the app, to say which subscription they mean.
- A push names nobody. When it is about something the partner did, the title says "Your partner" ("Partneren din"). For someone who turned the name on, their phone swaps those exact words for the name, so keep them.
- Never put an answer, a message, a topic, a game move or a place in a push. Every chat push has the same shape, so a Flirt chat looks like any other.
- The daily reminders rotate between three wordings, one per day. Question time stays in Paeonia's own voice, and says the partner has answered only when they have. A check-in reminder names what counts and how many days the streak has, from day 3, and never mentions losing it.
- A date reminder says what kind of day it is, never whose birthday by name or a countdown's title.

## App strings

- If a key has no generated `LocalizedStringResource` symbol, add or rename the catalog entry so one is generated.
- App Intents metadata is the one exception. The build reads an intent's `title`, its `IntentDescription`, its `@Parameter` titles and an entity's `TypeDisplayRepresentation` from the source text, and fails on a generated symbol there. Write those as `LocalizedStringResource("key", table: "Localizable", comment: "...")` and keep the key as a manual catalog entry. Strings an intent builds while it runs use generated symbols.
- Use `FormatStyle` and the system locale for dates, numbers, percentages and countdowns. Never build a sentence by concatenating strings.
- Keys read `feature.context.description`, such as `dailyPrompt.reveal.title`. Search for the phrase before you add a key (`scripts/xcstrings-get --text "<phrase>"`). Reuse a `common.*` key when the meaning is the same everywhere, such as `common.offline.message`. Give a short label such as "Play" its own key per screen, because other languages may need different words in different places.
- Avoid idioms, jokes and nested clauses, so the copy translates.

## Steps for a copy change

1. Edit catalogs with `scripts/xcstrings-set` or Xcode's editor, and read them with `scripts/xcstrings-get`. Delete a key with `--delete` when you remove its last caller.
2. If you renamed a key or changed its arguments, run `scripts/app-typecheck`.
3. Take one screenshot only when longer text lands in a one-line control, such as a button, chip or tab title. Otherwise copy needs no build, simulator or screenshot.
4. Quote the old and new text in both languages in your final reply.
