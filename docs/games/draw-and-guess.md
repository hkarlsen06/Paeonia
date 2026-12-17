# Draw & Guess

The first game and the worked example for every shared seam. Draw Something (2012) proved the async loop works on phones. The drawing canvas is what other game apps lack: each PencilKit stroke point keeps its time offset, so a drawing replays at the pace it was drawn.

- **A turn has two halves**, and guessing alone does not count toward the streak, because the turn isn't done until you draw back.
- **The pair's keyed code of the turn seeds the three word choices**, so they stay the same on every device and the server can't work them out.
- **The server never reads a word or a guess.** The bindings are in `ios/PaeoniaShared/Encryption/DrawGuessProtection.swift`. The server still sees difficulty, because points need it, and the hint count.
- **The round starts when the drawer picks a word**, not when they finish, so a partner who opens the game mid-drawing can guess at once.
- **"Keep drawing" sits where Done was** until the round ends, because Done is right under the canvas and a stroke that ends low can tap it.
- **Guessing uses letter tiles, in alphabetical order.** The 6-wide grid does not look like a keyboard, so a QWERTY order would not help.
- **Tile notes follow position, not correctness**, because a note that changed for a right letter would give the word away.
- **"Show me" and "Show a letter" wait for Done**, because the drawing can still change while the partner draws live.
- **Every attempt is saved**, so the drawer watches the guesses arrive. That is the drawer's payoff for the turn.
- **Hints decide nothing on the server.** The guesser's phone holds the word to build the tiles. Cheating is not a real risk between partners, so the server can't stop a drawer who calls their own word hard, or a guesser who reads the word off the phone.
- **The game has its own relay room**, so it doesn't share the relay's socket cap with the Us tab and the widget canvas.

## Scoring

- **Against each other.** Both partners draw and guess equally often, so the gap between totals comes down to skill.
- The speed clock is what the guesser's own screen showed. Watching live, it starts at the drawer's first stroke, so a drawer who does something else first doesn't use it up. Whether the competitive reading time is usable with VoiceOver is untested.
- A personal best is decided when the guess arrives and stored on the round, so a later faster solve doesn't change older rounds.
