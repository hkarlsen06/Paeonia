# Mind Meld

Both partners type a word without seeing the other's. When the words differ, both try to name one word that connects them, until they say the same word. Norwegian "Tenk likt". Shared rules are in the `paeonia-games` skill.

## Decisions

- **Always together.** Mind Meld is cooperative, so it ignores the play style and shows only shared numbers.
- **Near misses are the couple's call.** Same stem or a one-letter difference shows "So close!", and either partner can tap "Count it" without the other agreeing, because both win together. The stemming also pairs a few unrelated words, such as "number" and "numbing", which is why it asks instead of deciding.
- **A game has a round limit**, then ends softly. There are no timers.
- **Repeats are blocked.** Nobody can lock in a word either partner already said in the game. Near misses of an earlier word are allowed. The phone checks this, because only the phones can read the words. The server compares words only through keyed tags made for that one round.
- **Lock in is final**, and Return only closes the keyboard, so a stray tap never locks in a word.
- **Locking in counts toward the streak**, once per round and person.
- **The "Surprise me" words live on the phone** (`MindMeldStarterWords`), for round 1 only. Unlike the other games' word lists, the server never needs them: a surprise word only fills the draft, so it works offline and costs no request. They are concrete and evocative, such as volcano, grandma, pizza or fjord, so the first reveal is funny.
