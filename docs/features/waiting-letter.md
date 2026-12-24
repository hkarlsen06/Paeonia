# The letter written while waiting

Someone who waits for their partner to use an invitation can write them a letter, one unfinished sentence at a time, until the partner joins. Then they see who joined and give it.

## Decisions

- **It stays on this phone until its author gives it.** No server learns that it exists, and no screen or action of it is counted, because a screen name alone would tell. The writing screen says that it is only on this phone, and when it is deleted.
- **Inviting comes first.** Nothing about the letter shows in the sitting that makes the invitation, so it adds nothing to onboarding. The row comes when the person opens the app again, or comes back after ten minutes or more away from it, and nobody has joined (`WaitingLetterModel.hasReturned`). Sending the code in Messages and coming back is still the first sitting, and so are many short trips. Whether they tapped Share or Copy makes no difference, since the code can also be read out loud. A letter with something in it always has its row.
- **The words go on right after the beginning.** The paper is one text view (`WaitingLetterField`) where the beginning can't be changed or selected.
- **Giving is one tap, after the author has seen who joined.** The give screen (`WaitingLetterGivingView`) opens wherever Us does (`mayOpenWaitingLetter`): with open keys, or without a connection on what the phone has saved. A letter given without a connection is sent once the keys are open. The screen has the button that gives only when it can show the partner's name. That is always the name their own phone shared (`PartnerName.sharedName`), on the give screen and where the card says "Robin is here". Everywhere else Us shows the nickname. Someone can type a nickname before the name has come, and it would hide that somebody else used the code. The partner's phone shares the name while Paeonia is open there, so someone who puts the phone away right after joining shares it later. Until it is here the give screen doesn't come after the celebration, and the card on Us opens it with a line that says why the letter can't be given yet. The letter can be read, changed and deleted there. If the name comes while that screen is open, Give appears and takes no tap for the first second, because at the largest text sizes it can come up under a finger on its way to Later. When the name comes, the card says "Robin is here", and so does the give screen the first time it opens from there (`greetsPartner`). Nothing opens by itself on Us, because the person may be doing something else. It is said once, and only while the partner is new. The card stops when the person leaves the app after having had it in front of them (`hasGreetedOnUs`). Someone who joined with their partner's code, or whose former partner came back, knows who is here, so the end of their celebration counts as said (`meetPartner`). A push that wakes the app sends nothing.
- **The way out comes before the tap.** "Wrong person?" is always in sight at normal text sizes. VoiceOver reads it before Give at every size, and where the buttons scroll with the page it also stands before Give. It is offered the day the partner joins and the day after. Later the ordinary way out in settings says what leaving an established relationship means.
- **It becomes an ordinary letter.** The tap makes one `LetterSend` with the `blank` card and sends it through `letters:send_letter`, so every released app can open, report, download and delete it.
- **A letter not given has one place on Us.** It has a card of its own for those two days, and then a row in the Mail card.
- **The partner learns nothing before that.** The invitation, the join screen and the first day don't mention it, and nothing tells them that their partner chose Later.
- **Nobody is hurried.** The invite screen doesn't show whether the invitation was opened or how long it has been, and there is no reminder to write more. The row is never marked as done, so it doesn't look like the end of inviting. With VoiceOver, very large text or a low window, Share scrolls with the page, and then the row comes after it.
- **No sexual or romantic prompts that need the partner's yes.** Private topics need both partners' consent, and there is no partner yet (`WaitingLetterStart`).
- **At most ten sentences of 190 characters.** That fits in one letter's note.

## When the partner joins in the middle of a sentence

The paper stays open, and "Robin is here" comes beside its close button (`WaitingLetterNews`). It stays there until the paper is put away. Its tap calls the same `close()` as the close button: the keyboard's last correction goes into the sentence, the paper closes, and the celebration plays. Every keystroke is saved already, and a sentence that isn't finished waits in the letter. The root says who joined through `inviterTaskJoiner`, and shows its banner only over the first question.

A real couple sees this only if the keys are ready before the account says that they are paired, and in six pairings between two simulators it never happened. The inviter's phone waits for the joiner's phone to propose the couple's keys. Until they are accepted, `mayPresentProtectedContent` is false, so `RootView+Encryption` sets `inviterTask` to nil and takes the invite screen away with the paper. The connecting heart follows, then the celebration. The words are saved, and the give screen comes after that. The sample data has no keys and skips this. The first question works the same way.

While the couple is paired, `inviterTask` keeps the invite screen up without showing it, and the celebration waits. So a task counts only if it opens over the invite screen before the partner has joined, and it ends when another screen, such as a join link's, takes that place. If nothing is open over the hidden screen after all, the root ends the task within a second.

## A sentence that isn't in the envelope

The partner can join while a sentence is still on the paper, finished or not. Give deletes it, so the give screen says that it isn't in the envelope, and then "Tap the letter to add it". The envelope opens the reading sheet, where one tap puts the sentence in. If it's the only sentence, there is no Give, and the button and the envelope open the paper instead.

Reading the letter first is a choice. "Tap it to read it" is small print under the envelope and not a button, because a button there looked like a step before Give. With VoiceOver the envelope is the button, called "Read your letter".

## From the celebration to Us

Continue on the celebration opens the give screen once. After Give or Later, `openUsFromCelebration` takes the celebration down while the give screen still covers it, `UsArrival` puts Us in place, and the give screen fades. If the give screen closes for another reason, such as locked keys, the celebration is still there and goes on by itself. Links and the questions about notifications and location wait while the give screen is up. So do the app's banners: the screen has a banner center of its own for what goes wrong there, because news about the partner could cover the line that says a sentence will be deleted.

Us opens at the top then, on the partner. "Things to try" keeps its place further down, and Us doesn't scroll to it or draw the outline. This holds for every couple that begins with a letter, also after Later (`WaitingLetterModel.isForCouple`, `FirstStepsLanding.Place`). Without a letter, Us opens on the things to try. The root decides it when it builds Us behind the celebration (`prepareUs`), before the give screen is up.

## When it can't be sent

The app tries for as long as it is open, at most two minutes apart. After three failures a card on Us says so. There the author can read the letter, delete it or try again. "Try again" makes a new request with the same letter id, because the server can refuse one request for good, and it stores one letter for each id. A letter that Mail lists as sent has arrived, even if the answer was lost.

## The file

`WaitingLetterStore` keeps one file per person in Application Support. It is encrypted with the app's own key, locked with the phone and left out of backups. Every change goes straight to the file in one step (`update`), so typing after a sign-out never brings a removed letter back. When the phone refuses a save, as when it is full, the newer words stay on screen with a note, and the next change or the next look at the file saves them.

`WaitingLetter.Stage` says whose the letter is:

| Stage | Meaning | When the relationship ends |
|---|---|---|
| `waiting` | Nobody has joined | Stays. `settled` deletes it if a couple came and went after it was started |
| `offered` | Waits for this couple's author to give it | Deleted |
| `given` | Being sent. The same letter goes out until the server has it, and then the phone deletes its copy | Deleted |
| `kept` | The author said the wrong person joined | Stays for the next partner. If leaving failed and the couple ends more than a day later, it is deleted |

A purge that comes from the access check doesn't take the letter of a couple younger than 30 days (`waitsForServer`). When the check fails right after a pairing, the app falls back on what it saved before the pairing and purges as if the new couple had ended. The server reports a real end for 30 days, and `settled` deletes the letter then.

The purge can't decide about `waiting`. The server keeps the row of an ended relationship, so the permanent purge can run again at a launch long after, and would take a letter that has nothing to do with that couple.

Signing out and deleting the account delete the file at any stage. If nobody joins, it is deleted 30 days after the invitation ran out. A new code moves that date, and "Wrong person?" sets it to 30 days from that day.

## Looking at it

The scenarios are in `DeveloperScenario+WaitingLetter.swift`. The whole way runs in `local-flow-pairing` with `-paeonia-scenario-partner-joins 0` and `-paeonia-scenario-partner-joins-after <seconds>`, or `letter` to have the partner join once a sentence is written. The letter's clock stands still there, and `-paeonia-scenario-minutes-away 10` makes the next trip out of the app take ten minutes, after which the row is there. `1,10` makes the first one a minute and the second ten. `-paeonia-scenario-unnamed-partner` leaves the partner's name out. Add `-paeonia-scenario-reduce-motion YES` to a writing or giving scenario to see it with Reduce Motion.
