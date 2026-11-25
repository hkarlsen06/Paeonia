# Mind Meld

Both partners type a word without seeing the other's. When the words differ, both try to name one word that connects them, until they say the same word. Norwegian "Tenk likt". Shared rules are in the `paeonia-games` skill.

## Decisions

- **Always together.** Mind Meld is cooperative, so it ignores the play style and shows only shared numbers.
- **The partner's word stays on the server until both have locked in.** The phone never compares the two words, because it never sees the partner's word before the reveal. The relay carries only "here" and "typing", never a letter.
- **Matching is forgiving.** The server ignores case, spaces, punctuation and accents, and treats ae, oe and aa as æ, ø and å.
- **Near misses are the couple's call.** Same stem or a one-letter difference shows "So close!", and either partner can tap "Count it" without the other agreeing, because both win together. The stemming also pairs a few unrelated words, such as "number" and "numbing", which is why it asks instead of deciding.
- **A game runs at most 10 rounds**, then ends softly. There are no timers.
- **Repeats are blocked.** Nobody can lock in a word either partner already said in the game. Near misses of an earlier word are allowed.
- **Lock in is final**, and Return only closes the keyboard, so a stray tap never locks in a word.
- **Locking in counts toward the streak**, once per round and person.
- **The "Surprise me" words live on the phone** (`MindMeldStarterWords`), for round 1 only. Unlike the other games' word lists, the server never needs them: a surprise word only fills the draft, so it works offline and costs no request. They are concrete and evocative, such as volcano, grandma, pizza or fjord, so the first reveal is funny. The game language picks the list, but a couple can type in any language.
