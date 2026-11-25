# Story Chain

The partners write one story together, one or two sentences at a time. Norwegian "Skrivestafett", the school exercise where people take turns writing a story. Shared rules are in the `paeonia-games` skill.

## Why this game

It becomes the couple's own, with inside jokes, places and the dare words they give each other. Live letters turn it into improv when both are online, and nothing is lost when only one is.

## Decisions

- **Live letters.** When both have the game open, the waiting partner watches every letter as it is typed, deletions included.
- **The writer always knows.** While the partner watches, the writer sees "[Name] is reading along". There is no setting to hide typing.
- **The dare word.** After a line, the writer may give the partner a word their next line must use. The live draft never carries the dare word, so it stays a surprise until the partner's turn opens.
- **The dare check is "the line contains the word"**, ignoring case, so "hunden" and "gårdshund" both count for "hund". The phone and the server run the same check.
- **A line is counted in characters, not sentences**, though the composer asks for one or two sentences.
- **The writer can end the story from line 8, and line 20 always ends it.** The partner who did not write the last line names the story, then starts the next one.
- **Lines are final.**
- **No points** in either play style. A story has no winner.
- **Sending a line counts toward the streak.** Naming a story alone does not.
- **A refused line goes back into the next composer**, whatever story that is, because user content is never dropped silently. A half-written line is saved on the phone.
- **A refused start drops the moves queued for that story** (lines, title, seen mark, star) instead of retrying forever.
- **One reminder per turn.** Starting a story continues the starter's turn, so it earns no second reminder.

## Writing openings and dare words

- An opening comes from Paeonia: third person about invented characters and places, with no "I", "we", "our" or "you" (in Norwegian no "jeg", "vi", "vår", "du" or "deg"). One sentence, concrete and open, something a 16-year-old can continue at once. Nothing scary, sad, sexual or about real people.
- A dare word is a single concrete noun. Because the check is "the line contains the word", avoid nouns whose plural or definite form changes the stem: English "knife", "mouse", "story", "city", Norwegian "bok", "mann", "hånd", "sykkel", "nøkkel". "balcony" left the list because "balconies" fails the check, and "skatt" (also "tax") became "skattekart" because "skattekiste" becomes "skattekista".
- `lib/storyChain.test.ts` checks both lists.
