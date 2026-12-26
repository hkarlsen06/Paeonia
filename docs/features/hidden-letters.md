# Hidden letters

While the partners are together, the visit card on Us offers to hide a letter that arrives on their first evening apart. It is a letter with a set time (`delivery_kind` `at`), so older apps show it like any other. What sets it apart on the server is `letters.goodbye`, which keeps it back until the visit is over.

## The page

- **One page, one button** (`HiddenLetterPage`). The developer turned down an earlier version with four steps, because it had too much text and nothing centered (24 December 2026). The paper holds the words, a photo and the picture on the card. One line under it says until when the letter is secret, and opens the wheel.
- **The button says "Hide the letter", not "Send letter".** The partner may sit beside the author, and the offer says hide. The errors mention no letter and nothing hidden (`MailError.message(hidesLetter:)`), because a banner can stay on Us after the page closes.
- **The envelope closes once the letter is saved** (`HiddenLetterSealing`), without a sound, and then the page leaves by itself. When the letter couldn't be saved, the paper comes back with everything on it.
- **There is still one draft per person.** Closing the page keeps the letter, and an empty one goes. An ordinary letter with something in it stays, and the offer asks before it opens that one.

## When it arrives

- **It never goes at once.** `LetterDraft.goodbye` marks the draft, and wherever an ordinary one falls back to "now", `unpickedDelivery` gives an evening instead. `HiddenLetterTests` holds this.
- **21:15 on the last day of the visit.** Visits that overlap or follow on the next day count as one. If that is less than three hours away, it is the next evening. The author can pick another time, but not before the day they part.
- **With the partner's time zone known, it is their first evening apart too.** 21:15 here stays when it is between 21:15 and midnight on their clock, as from London to Oslo. Otherwise it is the first 21:15 on their clock after 21:15 here, and the line says whose time it is. While the two have different dates, it names the weekday, because "tomorrow" could mean either one's.
- **It never arrives while they are still on the visit it was hidden during** (the developer, 26 December 2026: "please just fix that now"). When either partner makes the visit longer, the letter moves to the same clock time on the new last day. See [When the visit changes](#when-the-visit-changes).
- **Nothing tells the author that the letter moved**, because the partner may be looking along. Sent shows the new time, and so does the page when they open the letter to change it. When only the phone knows of the longer visit so far, closing the page without saving asks first.
- **A change that did not reach the server never shows as saved.** `MailViewModel.hidOldTime` compares what the author picked with what the server has.
- **A lost answer never makes a second letter.** When an earlier try turns out to be saved and the author has written more since, the page goes on as a change to that letter. When it was unsent on another device meanwhile, the page keeps the words as a new one (`LetterComposer.settle`).

## When the visit changes

The author's phone may be off when the partner makes the visit longer, and either phone may run an app from before hidden letters. So the server moves the letter.

- **What the app sends** (`p_goodbye`, `SentGoodbye`): the visits the letter waits for, their last day, the time zone its time was told in, and the author's own. The server adds the time the author asked for. An ordinary letter with a set time never gets this and never moves.
- **Only ever later** (`goodbyeLetterTime`). The author was shown a time, so a visit that ends sooner, moves earlier or is cancelled changes nothing. The author can still pick an earlier time themselves.
- **A time picked for the last day moves to the new last day.** A time picked for after the visit stays as long as they have parted by then. Otherwise it is the first such clock time from 21:15 on the new last day, so 10:00 becomes the morning after they part, not their last morning together. The app moves a letter that isn't hidden yet by the same rule (`LetterGoodbye.arrival`), and both sides have tests with the same times.
- **Which visits count** (`visitsTogether`, `CoupleVisits.lastDay(of:)`): one that holds the last day the letter was hidden for, one it names, and any that overlap those or start the day after. One it names counts only while it starts no later than the day after that last day. Edited into June, the visit is another meeting, so tonight's letter arrives tonight.
- **A trip postponed on its first day, before they meet, lets the letter arrive at its original time.** The server can't tell that from a visit that was edited into the next one, and a letter that waits for months is worse.
- **A last day with the wrong year takes the letter along.** Correcting the visit doesn't bring it back, but the author can pick an earlier time.
- **A letter moves at most a year at a time** (`goodbyeNow`). Visits in a row can go on for many years, and Convex refuses a job more than five years ahead. One letter that failed that way would stop the sweep that delivers everyone's.
- **New words don't move a letter again.** A change that keeps the time the visit gave the letter also keeps the time the author first asked for (`deliveryAfterSave`, `LetterDraft.movedTime`). Otherwise Tuesday 20:00, where the longer visit put a letter for Sunday 20:00, would count as picked for after the visit and become Wednesday.
- **Checked in three places.** A save answers with the later time when the server knows of a longer visit. A changed visit starts `follow_visits`, so Sent shows the new time soon after. `deliverLetter` looks once more before any letter arrives, so no path gets around the rule.
- **The partner learns nothing.** `save_visit` starts that job whether or not a letter waits, so its answer, time and errors are the same. Nothing the partner's phone reads or is sent changes, and their data download has no letter from the other.
- **An app before 1.1 can change a hidden letter**, because Sent shows it as an ordinary one. It sends no `p_goodbye`, so the letter keeps the one it has and still waits for the visit to end, unless its author sends it now.
- **What the server can't know.** A visit made longer on a phone that has no connection until after the letter's time comes too late.

## What Us shows

- **The offer** shows to both partners alike while a saved visit holds today, so it never says that the other has written. There is no push and no badge. The x hides it for that visit, on this phone only. On the last day it goes away at 18:15, when a letter could no longer arrive that evening.
- **Two phones near each other without a visit get no offer.** The app can't tell when they part, and they may simply live together. "Together today" already offers to save a visit.
- **Nothing about a hidden letter until the visit is over.** Until then Us looks as if the offer was closed, and "Write a letter" doesn't say that a draft waits. The letter is in Sent, where it can be changed or unsent. After the visit, the visit card says when it arrives.
- **No screen with its words comes up after hiding it.** From Us it goes back to Us, and from Mail to Received. When the answer was lost and the letter turns out to be saved, a notice says so without mentioning a letter.

## What the phone remembers

`GoodbyeNotes` lives in the visits cache on this phone: which offer was closed, the last hidden letter with the visit it was set for, and the time zone the partner last had while the two were apart. Leaving the couple or signing out removes it. On the author's other devices the letter is in Sent, and changes there use the ordinary composer.

The zone has three rules on the phone. It is one value without a place or a date. It is used only while the server says that the partner shares their location, and it goes when they turn sharing off. A pause changes nothing, because it must not show. `VisitsCaching.changeGoodbyeNotes` keeps it only beside a saved visit, and drops a change to the notes that started before a purge. When a letter's time was told on the partner's clock, the server keeps that zone on the letter until it arrives or is unsent. The author's data download leaves it out.
