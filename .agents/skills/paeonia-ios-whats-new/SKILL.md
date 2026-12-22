---
name: paeonia-ios-whats-new
description: Write evidence-based Paeonia iOS App Store release notes in English and Norwegian Bokmal, update metadata, and regenerate local ASC metadata.
---

# Paeonia iOS what's new

## Baseline

Use the newest `v*` tag, which is made when a version goes on sale and names its build. A git ref in the request wins.

## What belongs

Read `git log <ref>..HEAD -- ios/ backend/`. Include `backend/` only where it changes what the iOS user sees (auth, pairing, subscriptions, sync, notifications, media, privacy, reliability).

- List each user-facing change on its own, the most important benefit first. For an expedited review, lead with the critical fix.
- Collapse internal work into one final generic line, but add no generic bug-fix or performance line when only internal work changed.
- Claim only what the inspected changes support, including any editorial guidance the user gives. If nothing user-visible changed, say so and leave the release notes unchanged unless the user supplies approved wording.
- Follow the `paeonia-copy` skill.

## Writing

- Write English and Norwegian Bokmal together, as `-` bullets starting with a verb (`Added`, `Fixed`, `Improved`, `Lagt til`, `Rettet`, `Forbedret`).
- Natural Bokmal, not a literal translation.

## Update

Unless the user asks for a draft only, change just `metadata.en.release_notes` and `metadata.nb.release_notes` in `ios/Scripts/appstore-metadata-source.json`, then run `bun run --cwd ios generate-metadata`. When `MARKETING_VERSION` is still the released version, raise it first, or the notes land on the released version. Check that the generated diff holds only the new notes.

Add the version to `ios/app-store/review.json` too, in English. `new` tells App Review what is new, one specific line each, because Apple rejects generic descriptions. `sinceVideo` follows `docs/release/app-review-recording.md`. Do not upload unless the user asks.

## Reply

Show both locales' notes, the ref used, and the dry-run (`bun run app-store metadata`) and upload (`--apply`) commands.
