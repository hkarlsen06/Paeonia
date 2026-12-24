# The letter written while waiting

Someone who has sent an invitation can write their partner a letter, one unfinished sentence at a time, until the partner joins. Then they see who joined and give it.

## Decisions

- **It stays on this phone until its author gives it.** No server learns that it exists, and no screen or action of it is counted, because a screen name alone would tell. The writing screen says that it is only on this phone, and when it is deleted.
- **Giving is one tap, after the author has seen who joined.** The give screen (`WaitingLetterGivingView`) needs open keys and the partner's name. A push that wakes the app sends nothing.
- **It becomes an ordinary letter.** The tap makes one `LetterSend` with the `blank` card and sends it through `letters:send_letter`, so every released app can open, report, download and delete it.
- **The partner learns nothing before that.** The invitation, the join screen and the first day don't mention it, and nothing tells them that their partner chose Later.
- **Nobody is hurried.** The invite screen doesn't show whether the invitation was opened or how long it has been, and there is no reminder to write more. The row is never marked as done, so it doesn't look like the end of inviting. With VoiceOver, very large text or a low window, Share scrolls with the page, and then the row comes after it.
- **No sexual or romantic prompts that need the partner's yes.** Private topics need both partners' consent, and there is no partner yet (`WaitingLetterStart`).
- **At most ten sentences of 190 characters.** That fits in one letter's note.

## The file

`WaitingLetterStore` keeps one file per person in Application Support. It is encrypted with the app's own key, locked with the phone and left out of backups. Every change goes straight to the file in one step (`update`), so typing after a sign-out never brings a removed letter back.

`WaitingLetter.Stage` says whose the letter is:

| Stage | Meaning | When the relationship ends |
|---|---|---|
| `waiting` | Nobody has joined | Stays. `settled` deletes it if a couple came and went after it was started |
| `offered` | Waits for this couple's author to give it | Deleted |
| `given` | Being sent. The same send is repeated until the server has it, and then the phone deletes its copy | Deleted |
| `kept` | The author said the wrong person joined | Stays, for the next partner |

The purge can't decide about `waiting`. The server keeps the row of an ended relationship, so the permanent purge can run again at a launch long after, and would take a letter that has nothing to do with that couple.

Signing out and deleting the account delete the file at any stage. If nobody joins, it is deleted 30 days after the invitation ran out. A new code moves that date.

## Looking at it

The scenarios are in `DeveloperScenario+WaitingLetter.swift`. The whole way runs in `local-flow-pairing` with `-paeonia-scenario-partner-joins 0` and `-paeonia-scenario-partner-joins-after <seconds>`, or `letter` to have the partner join once a sentence is written. Add `-paeonia-scenario-reduce-motion YES` to a writing or giving scenario to see it with Reduce Motion.
