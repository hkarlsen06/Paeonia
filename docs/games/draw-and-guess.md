# Draw & Guess

The first game and the worked example for every shared seam. One partner draws a word, and the other guesses it from the drawing as it plays back. Shared rules are in the `paeonia-games` skill.

## Why this game first

- It works across time zones and gets better when both partners happen to be online. Draw Something (2012) proved the async loop works on phones.
- It uses the drawing canvas, which other game apps lack. Each PencilKit stroke point keeps its time offset, so a saved drawing replays at the pace it was drawn.
- It built the turn engine, the drawing replay and the history that Odd Creatures reuses.

## Decisions

- **One turn, two halves.** Guess your partner's drawing, then draw back. The very first turn starts at drawing. Guessing alone does not count toward the streak, because the turn isn't done until you draw back.
- **The drawer picks one of three words**, easy, medium or hard, fixed when the turn begins, or draws their own word, which is how a couple uses inside jokes. The drawer's phone picks the three from the bundled word list, skipping words the drawer was offered before and words of recent rounds. The pair's keyed code of the turn seeds the pick, so the three stay the same on every device and the server can't work them out. A word offered only to one partner can later be offered to the other.
- **The server never reads a word or a guess.** Both travel sealed, padded to one length. The server decides a guess by comparing the drawer's and the guesser's keyed codes of the answer, made per round with the pair secret, and drops the drawer's code when the round ends. It still sees the difficulty, because points need it, and the hint count. The bindings are in `ios/PaeoniaShared/Encryption/DrawGuessProtection.swift`.
- **The round starts when the drawer picks a word**, not when they finish, so a partner who opens the game mid-drawing can guess at once.
- **Done is not final.** Until the round ends, "Keep drawing" sits where Done was, because Done is right under the canvas and a stroke that ends low can tap it. The guesser sees it as the drawer still drawing: their guesses, hints and clock stay.
- **Guessing uses letter tiles, not the keyboard.** The tiles are alphabetical, because the 6-wide grid does not look like a keyboard and a QWERTY order would not help.
- **The tile notes follow position, not correctness**, because a note that changed for a right letter would give the word away.
- **"Show me" and "Show a letter" wait for Done**, because the drawing can still change while the partner draws live.
- **Every attempt is saved.** The drawer watches the guesses arrive, live or afterward ("They tried CAT, then HAT..."). That is the drawer's payoff for the turn.
- **Hints decide nothing on the server.** The phone picks which letters a hint shows, and the server only counts them. The guesser's phone holds the word to build the tiles. Cheating is not a real risk between partners, so the server can't stop a drawer who calls their own word hard, or a guesser who reads the word off the phone.
- **A correct live guess ends the round at once**, with the drawing as it is. The roles swap, and two partners online can play back and forth without leaving the screen.
- **The game has its own relay room**, so it doesn't share the relay's socket cap with the Us tab and the widget canvas.

## Scoring

- **Together.** One shared score. A correct guess adds the word's points. A miss takes nothing away.
- **Against each other.** The drawer gets the word's points for a right guess. The guesser gets them plus a speed bonus and a first-try bonus. Both partners draw and guess equally often, so the gap between totals comes down to skill.
- The speed clock is what the guesser's own screen showed. Watching live, it starts at the drawer's first stroke, so a drawer who opens the canvas and does something else first doesn't use it up. For a guesser with VoiceOver on or descriptions always shown, it starts when the finished drawing arrives with its description. Whether the competitive reading time is usable is untested.
- Any hint takes away both bonuses for the round. Hints never change the word's points.
- A personal best is decided when the guess arrives and stored on the round, so a later faster solve doesn't change older rounds.
