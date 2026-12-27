# Story Chain

Norwegian "Skrivestafett", the school exercise where people take turns writing a story. Live letters turn it into improv when both are online, and nothing is lost when only one is.

- **There is no setting to hide typing.** The writer sees "[Name] is reading along" while the partner watches.
- **The live draft never carries the dare word**, so it stays a surprise until the partner's turn opens.
- **The dare check is "the line contains the word"**, ignoring case, so "hunden" and "gårdshund" both count for "hund".
- **No points in either play style.** A story has no winner.
- Sending a line counts toward the streak. Naming a story alone does not.
- **A refused line goes back into the next composer**, whatever story that is, because user content is never dropped silently.
- **Unsent words wait out a lapse of premium.** The shared stories leave the phone, and the draft and refused lines stay for the same couple (`StoryChainCache.hideStories`). Signing out, leaving and deleting the account remove them.
- **A refused start drops the moves queued for that story** instead of retrying forever.

## Writing openings and dare words

- An opening is third person about invented characters and places, one concrete, open sentence. Nothing scary, sad, sexual or about real people.
- A dare word is a single concrete noun whose plural and definite forms keep its stem, because the check is "the line contains the word". `backend/convex/lib/storyChain.test.ts` checks both lists.
