---
name: paeonia-questions
description: Add, edit, version, localize or sync Paeonia questions (daily questions, topic questions, Flirt) in backend/questions/. Use for any question prompt, answer kind, topic, or catalog sync to a backend.
---

# Paeonia questions

Questions are content, not schema. The markdown tree in `backend/questions/` is the source of truth, and `scripts/sync-question-catalog` uploads it to Convex (`catalog:sync_catalog` in `backend/convex/catalog.ts`). Paeonia writes every question. No question may sound like the partner wrote it.

Before you write or change any prompt text, read [writing.md](writing.md). It holds the voice rule, what makes a good question, and the Topics, Flirt and Norwegian rules.

## 1. Check for duplicates

Look for the same intent, not only the same words. `scripts/sync-question-catalog --list` prints every question's key, status, answer kinds and both locales' prompts, and `--collection system` or `--collection topic` and `--status active` narrow it. Compare keys, prompts, short prompts and answer kinds. If the intent exists, skip the new question or edit the existing one (step 4). A topic question must not repeat a daily question's intent, or the other way round.

## 2. Write the files

```text
backend/questions/
|-- system/<question_key>/              daily questions
|   |-- question.md
|   `-- versions/v001/
|       |-- version.md
|       `-- locales/{en,nb}.md
`-- topic/<topic_key>/
    |-- topic.md
    |-- locales/{en,nb}.md
    `-- <question_key>/                 same layout as a system question
```

Each file is YAML front matter only. Copy a neighbouring question for the exact shape (prompts use the `>-` block style). `scripts/sync-question-catalog --check` validates the fields and lints the text, and the pre-commit hook runs it on a commit that touches `backend/questions/`. Limits to know: `prompt` 3-500 characters, `short_prompt` 3-160, topic `title` 1-60, topic `subtitle` at most 160, and `private: true` on `topic.md` for Flirt, so its chat pushes name only the sender. An `either_or` version adds `option_a` and `option_b` to each locale.

Rules:

- `<question_key>` is stable lowercase snake case naming the lasting intent. It ties together answer history, resurfacing and suppression.
- Both `en` and `nb` locales are required.
- New questions start with `status: draft` on the question and the version. Switch both to `active` after a clean `--check` and dry run.
- Daily questions: `resurfaceable: true` with `resurface_after_months: 6` for evergreen prompts, `resurfaceable: false` for one-time prompts that would feel stale if repeated.
- Topic questions: `resurfaceable: false`, `resurface_after_months: null`, and `sort_order` with the easiest questions first. A topic with `status: draft` stays hidden even when its questions are active.

## 3. Pick answer kinds

A version has one or two answer kinds. The app shows the composer for exactly those kinds, so the kinds must match what the prompt asks the person to do.

- `text`: the default for reflective prompts.
- `photo`: the answer is something the person can show. A prompt about a photo, a screenshot, or an object near them takes `photo`, usually with `text`.
- `voice`: tone, presence or hearing the person matters.
- `partner_choice`: the answer is one member of the couple.
- `either_or`: the prompt offers exactly two options ("Would you rather spend a week by the sea or in the mountains?").

`text` + `photo`, `text` + `voice` and `text` + `partner_choice` show both inputs at once. The person can send either part or both, and the prompt invites both without demanding either: "Show or describe...", "Write it or say it", "Pick or describe...". Other two-kind pairings show a picker and send one mode. `photo` and `voice` never go together, because the app reads which kind a reveal shows from the version's answer kinds.

`either_or` stands alone or pairs with `text`, which adds an optional "why" line under the two options. Each locale then carries `option_a` and `option_b` in the order the prompt names them, at most 40 characters, written as plain options ("By the sea", never "I'd pick the sea"). They must read well in "You picked X. Robin picked Y." and "You both picked X".

Name a mode in the prompt only when its kind is allowed: "Send a photo" needs `photo`, "Record a voice note" needs `voice`.

## 4. Edit an existing question

Until launch, edit the active version's locale files and `version.md` in place and sync (step 5). The dry run lists `wording update for ...` and `answer kinds update for ...`, and the sync rewrites that version on the deployment, so the fix reaches questions already handed out. Do not add a version folder for a wording fix. Use a new key when the intent changes, so old answers no longer count as history for the new prompt.

At launch, synced versions become immutable again (`docs/mvp-release-checklist.md`), and a changed wording or answer kind then needs a new `versions/vNNN/` with the old version retired.

To stop a question from being picked, retire it. A retired version gets `status: retired` and `retired_at` set to the current UTC time (`"2026-10-28 01:19:06+00"`). Keep the files of any question that has answers.

## 5. Sync

From the repository root:

```bash
scripts/sync-question-catalog --check      # parses and lints, contacts no deployment
scripts/sync-question-catalog              # dry run: also lists pending changes
scripts/sync-question-catalog --apply      # uploads, after a dry run of every chunk passes
scripts/sync-question-catalog --emit-json  # prints the payload, contacts no deployment
```

It targets the dev deployment in `backend/.env.local`. Add `--hosted` to target `api.paeonia.no`. It reads the admin key from `one-s` over ssh and passes it only to the Convex CLI. A hosted dry run works from any branch, and `--hosted --apply` runs only from a clean local `main`.

The sync rebuilds `topic_catalog`, the copy the topic screens read. Change catalog rows only through the sync, and never insert daily question instances by hand: the backend picks active questions and creates them.

## Done when

- `scripts/sync-question-catalog --check` passes. The pre-commit hook runs it on every commit that touches `backend/questions/`.
- The dry run lists only the changes you meant, and after `--apply` a second dry run prints "No catalog changes found."
- Every new or changed prompt passes each rule in [writing.md](writing.md), in both `en` and `nb`.
- Every prompt's answer kinds match what it asks the person to do.
