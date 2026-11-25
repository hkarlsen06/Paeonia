---
name: paeonia-copy
description: Paeonia's writing and localization rules. Use before writing or editing any text a person reads (app, widgets, notifications, site), String Catalog entries, docs, comments or release notes.
---

# Paeonia copy

Read `docs/agent-guides/writing-style.md` first and cut AI tells from all prose. For app strings, read `docs/agent-guides/ios-localization.md`: use generated String Catalog symbols, English and Norwegian Bokmål, and translator comments.

## Steps for a copy change

1. Edit the catalog with `scripts/xcstrings-set`, which validates it. Read entries back with `scripts/xcstrings-get <key>`.
2. If you renamed a key or changed its arguments, run `scripts/app-typecheck`.
3. Take one screenshot only when longer text lands in a one-line control (button, chip, tab title). Otherwise copy needs no build, simulator or screenshot.
4. Quote the old and new text in both languages in your final reply.

## Copy clarity

- All user-facing copy must be understandable to an ordinary 16-year-old.
- Avoid technical implementation wording in the UI.
- Do not expose internal terms like sync coordinator, entitlement, RLS, cron, JWT, pending mutation, backend, payload, tombstone, or migration to users.
- Translate technical state into human outcomes:
  - "Saved on this phone. We'll send it when you're online." instead of "Pending sync mutation."
  - "Your partner will see this when it finishes sending." instead of "Upload queued."
  - "You no longer have access to this relationship." instead of "Entitlement removed."
- Error messages must say what happened and what the user can do next.
- Only tell the user they are offline, or to check their connection, when the phone has no connection. Classify a thrown error with `PaeoniaFailure(error)` (`ios/PaeoniaApp/Shared/Utilities/PaeoniaFailure.swift`) and show connection copy only for `.offline`. A server error, a missing function, a refusal or a timeout may happen on a working connection, so their copy says something went wrong and to try again later. A full screen that says only that also shows `PaeoniaSupportLink`, so the user has somewhere to go when waiting doesn't help. `PaeoniaLoadFailureView` does both for a screen that could not load.
- If a phrase sounds correct to an engineer but awkward for a normal teenager, rewrite it.
