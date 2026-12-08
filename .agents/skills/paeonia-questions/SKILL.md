---
name: paeonia-questions
description: Add, edit, version, localize or sync Paeonia questions (daily questions, topic questions, Flirt) in backend/questions/. Use for any question prompt, answer kind, topic, or catalog sync to a backend.
---

# Paeonia questions

Questions are content, not schema. They live in `backend/questions/`, and `scripts/sync-question-catalog` uploads them.

Before you write or change any prompt text, read [writing.md](writing.md). It holds the voice rule, what makes a good question, and the Topics, Flirt and Norwegian rules.

## 1. Check for duplicates

Look for the same intent, not only the same words (`scripts/sync-question-catalog --list`). If the intent exists, skip the new question or edit the existing one (step 4). A topic question must not repeat a daily question's intent, or the other way round.

## 2. Write the files

Copy a neighbouring question for the files and their exact shape.

Rules:

- `<question_key>` is stable and names the lasting intent. It ties together answer history, resurfacing and suppression.
- New questions start with `status: draft` on the question and the version. Switch both to `active` after a clean `--check` and dry run.
- Daily questions: `resurfaceable: true` for evergreen prompts, `resurfaceable: false` for one-time prompts that would feel stale if repeated.
- Topic questions: `sort_order` with the easiest questions first. A topic with `status: draft` stays hidden even when its questions are active.

## 3. Pick answer kinds

The app shows the composer for exactly a version's answer kinds, so they must match what the prompt asks the person to do.

- `text`: the default for reflective prompts.
- `photo`: the answer is something the person can show. A prompt about a photo, a screenshot, or an object near them takes `photo`, usually with `text`.
- `voice`: tone, presence or hearing the person matters.
- `partner_choice`: the answer is one member of the couple.
- `either_or`: the prompt offers exactly two options ("Would you rather spend a week by the sea or in the mountains?").

`text` + `photo`, `text` + `voice` and `text` + `partner_choice` show both inputs at once. The person can send either part or both, and the prompt invites both without demanding either: "Show or describe...", "Write it or say it", "Pick or describe...". Other two-kind pairings show a picker and send one mode.

`either_or` with `text` adds an optional "why" line under the two options. Each locale's `option_a` and `option_b` follow the order the prompt names them, written as plain options ("By the sea", never "I'd pick the sea"). They must read well in "You picked X. Robin picked Y." and "You both picked X".

Name a mode in the prompt only when its kind is allowed: "Send a photo" needs `photo`, "Record a voice note" needs `voice`.

## 4. Edit an existing question

A synced version never changes: an answer keeps the words it was written for. A changed wording or answer kind needs a new `versions/vNNN/` folder, which retires the old version when it goes active. Daily questions already handed out keep their version. Use a new key when the intent changes, so old answers no longer count as history for the new prompt.

To stop a question from being picked, set its version's `status: retired`. Keep the files of any question that has answers.

## 5. Sync

Run `scripts/sync-question-catalog` from the repository root. `--help` lists the modes.

## Done when

- Every new or changed prompt passes each rule in [writing.md](writing.md), in both `en` and `nb`.
- Every prompt's answer kinds match what it asks the person to do.
