---
name: paeonia-copy
description: Paeonia's writing and localization rules. Use before writing or editing any text a person reads (app, widgets, notifications, site), String Catalog entries, docs, comments or release notes.
---

# Paeonia copy

Apply the `unslop` skill to all prose you write or edit, including docs, comments, release notes and user-facing copy.

## Voice

Paeonia's copy is warm, direct, calm and concise. It is never clingy, cutesy, guilt-driven, corporate, sarcastic or performatively romantic.

- An ordinary 16-year-old must understand every user-facing sentence without knowing anything about software. If a phrase sounds right to an engineer but awkward to a teenager, rewrite it.
- Say partner, relationship, private space, memory, check-in, drawing, milestone and invite. Avoid match, follower, feed, post, public profile, audience and viral.
- No fake urgency, and no streak wording that punishes. Make destructive and privacy-sensitive actions explicit.
- Never show internal terms such as sync, entitlement, queue, payload, JWT, RLS, cron, backend, migration or tombstone. Say what the person can see instead: "You no longer have access to this relationship." instead of "Entitlement removed."
- Routine saves and queued uploads show no message. The content stays visible and sends by itself.
- An error says what happened and what the person can do next.
- Tell the person they are offline, or to check their connection, only when the phone has no connection. Classify a thrown error with `PaeoniaFailure(error)` and show connection copy only for `.offline`. A server error, a missing function, a refusal or a timeout can happen on a working connection, so that copy says something went wrong and to try again later. A full screen that says only that also shows `PaeoniaSupportLink`, so the person has somewhere to go. `PaeoniaLoadFailureView` does both.
- The paywall is firm but transparent: "One subscription unlocks Paeonia for both of you", never "Your relationship deserves this".

## Push notifications

The copy is in `backend/convex/lib/notificationCopy.ts`.

- Never write "Open Paeonia" or the app name. Tapping opens the app, and iOS already shows its name. Say what is waiting: "Their answer is ready to see."
- Name the partner in the title when the push is about something they did.
- Never put an answer, a message, a topic, a game move or a place in a push. Every chat push has the same shape, so a Flirt chat looks like any other.
- The daily reminders rotate between three wordings, one per day. Question time stays in Paeonia's own voice and never names the partner. A check-in reminder names what counts and never mentions losing the streak.

## App strings

- Every user-facing string exists in English and Norwegian Bokmål, with a translator comment.
- Use generated `LocalizedStringResource` symbols, such as `Text(.dailyPromptRevealTitle)`. SwiftLint's `no_raw_localization_keys` rejects a raw key. If a key has no symbol, add or rename the catalog entry so one is generated.
- App Intents metadata is the one exception. The build reads an intent's `title`, its `IntentDescription`, its `@Parameter` titles and an entity's `TypeDisplayRepresentation` from the source text, and fails on a generated symbol there. Write those as `LocalizedStringResource("key", table: "Localizable", comment: "...")` and keep the key as a manual catalog entry. Strings an intent builds while it runs use generated symbols.
- Use `FormatStyle` and the system locale for dates, numbers, percentages and countdowns. Never build a sentence by concatenating strings.
- Keys read `feature.context.description`, such as `dailyPrompt.reveal.title`. Search for the phrase before you add a key (`scripts/xcstrings-get --text "<phrase>"`). Reuse a `common.*` key when the meaning is the same everywhere, such as `common.offline.message`. Give a short label such as "Play" its own key per screen, because other languages may need different words in different places.
- Avoid idioms, jokes and nested clauses, so the copy translates.

## Steps for a copy change

1. Edit catalogs only with `scripts/xcstrings-set` or Xcode's editor. It writes the file exactly as Xcode saves it, and the pre-commit hook refuses a catalog saved any other way. Read entries with `scripts/xcstrings-get`. Delete a key with `--delete` when you remove its last caller. A script that writes a catalog pipes its JSON through `scripts/xcstrings-set --format-stdin`.
2. If you renamed a key or changed its arguments, run `scripts/app-typecheck`.
3. Take one screenshot only when longer text lands in a one-line control, such as a button, chip or tab title. Otherwise copy needs no build, simulator or screenshot.
4. Quote the old and new text in both languages in your final reply.
