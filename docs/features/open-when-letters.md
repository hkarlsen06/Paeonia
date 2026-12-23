# "Open when" letters

A letter the partner opens when a moment comes, such as "Open when you can't sleep". It ships in 1.0.2.

## Decisions

- **The envelope comes first.** The author picks an ordinary envelope or a moment, then a card, the note and a photo. A letter for a moment has no arrival step, so it is sent from the photo step.
- **Four moments and a line of the author's own.** `LetterOccasion.suggested` lists the four. A suggested moment travels as a key, so each partner reads it in their own language. The author's own line is at most 60 characters.
- **The partner sees the envelope, who it is from and how many wait.** The envelopes are in Received, above the other letters. The Us tab says how many there are but never what is written on them.
- **Nothing asks the partner to open one.** These letters have a lavender seal, no pink edge, no badge and no tap hint, because a badge that stays until the letters are opened would get them all opened on the first evening. The envelope page offers "Keep for later". There is no lock and no limit per day.
- **The author sees whether each one was opened.** The partner is told so before opening. Until then the author can change or unsend it, as with any letter on its way. Unsending sends `p_unsend`, and the server refuses it once the letter arrived or was opened, so nobody loses a letter they are reading to a question that said they would never get it. Apps before 1.0.2 don't send it, and an ordinary letter that has just arrived can still be deleted from there.
- **At most 100 unopened letters per person.** The phone gets all of them at once, so a push never announces one the partner can't find. The next one is refused with `54000` and stays in the composer.

## What the server sees

It sees that a letter waits for a moment (`delivery_kind` `open_when`), when it was written or changed, and when it was opened. It never learns which moment.

The line on the envelope is its own field, `occasion`. It is sealed with the key both partners have and padded to 256 bytes, so every moment looks the same. The words, card and photo are gated like those of any letter.

## How it works

- The letter stays `sealed` with no `deliver_at` until `open_letter` moves it to `opened` and sets `delivered_at`. The delivery sweep, the badge and the recap never see it before that.
- `get_letters` gives the recipient a `for_later` list with the id, the author and the sealed envelope, and nothing else of the letter.
- The arrival push says that a letter came to keep for later, never the moment.
- The envelope is saved on the phone as soon as it is picked (`LetterDraft.awaitsCard`), so leaving before picking a card keeps it. An ordinary envelope holds nothing, so it is not saved.
- If this phone can't read the envelope, it says "Open when you need it" and the letter can still be opened.
- A report on an opened letter holds its words and photo if the person includes a copy, but not the line on the envelope. Before opening, the person can report their partner but not the letter.
- When a couple ends, these letters are hidden at once and deleted with the rest of what they shared, like every letter. An unopened one is never handed over.

## Older versions

An app from before 1.0.2 fails to read a `delivery_kind` it doesn't know, and with it the whole mailbox. So the server says nothing about these letters to an app that doesn't ask with `p_open_when`, not even to the author, and refuses to open one there. Once opened, a letter shows there like any other.

Each phone says in `register_user_device` that it knows these letters (`p_open_when`). Nothing goes by its version number. While the partner has active phones and none of them does, `send_letter` refuses with `55000`, and the composer says that the partner needs to update. Only phones that know these letters get the push. While the partner is signed out, the phone they used last decides. Someone without any registered phone counts as updated.

"Download my data" on 1.0.0 and 1.0.1 stops at a sealed value it doesn't know, so the server exports the envelope's line without its `p1.` prefix (`docs/privacy/data-export.md`).

**Deploy the backend before any app that has this feature.** The app sends `p_open_when` on every letter call, and an older backend refuses an argument it doesn't know, which stops all of Mail and device registration, and with it pushes.

## An approved new phone

When the partner has to approve a new phone, the couple gets a new shared key. The approval must then cover the unopened letters the approving partner wrote, or a letter that has waited for months stays locked. That rule is in `releasedHistory.ts` and must not depend on `delivery_kind`. The envelope needs nothing extra, because the approval already hands over the earlier shared keys.

## Checks

- `backend/convex/letters.openWhen.test.ts`: who sees what, older apps on both sides, pushes, changes, unsending and the data download on 1.0.0 and 1.0.1.
- `OpenWhenLetterTests` and `DailyProtectionLetterTests`: drafts, errors, files from 1.0.0, and the sealed envelope.
- `scripts/encryption-proof/app-offline` with `OpenWhenJourneyTests`: two people write, change, keep and open letters through the app's own code and a real local Convex. It uses no hosted service.
- The scenarios that start with "Open when" show every screen with made-up letters.
