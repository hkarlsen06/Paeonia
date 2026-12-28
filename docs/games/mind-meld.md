# Mind Meld

Both partners type a word without seeing the other's. When the words differ, both try to name one word that connects them, until they say the same word. Norwegian "Tenk likt".

- **Always together.** It is cooperative, so it ignores the play style.
- **Near misses are the couple's call**, and either partner can tap "Count it" alone, because both win together. The stemming also pairs a few unrelated words, such as "number" and "numbing", which is why it asks instead of deciding.
- **The phone blocks repeats**, because only the phones can read the words. The server compares words only through keyed tags made for that one round.
- **Return only closes the keyboard**, so a stray tap never locks in a word.
- **A refused word waits out a lapse of premium.** The shared game leaves the phone, and the word stays for the same couple (`hideSharedGame`), as in Story Chain.
- Locking in counts toward the streak, once per round and person.
- **The "Surprise me" words live on the phone** (`MindMeldStarterWords`). The server never needs them: a surprise word only fills the draft, so it works offline and costs no request.
