# Board games

Four in a Row, Dots and Boxes and Ultimate Tic-Tac-Toe share one turn engine, one table and one screen shell. Ludo runs on the same engine (`docs/games/ludo.md`). Shared rules are in the `paeonia-games` skill.

## Why these games

GamePigeon already has all three in iMessage. They earn a place here only with the twist: each partner's hand-drawn mark on every piece, a bet between the two of you, and a photo of the two of you that the Dots and Boxes boxes uncover.

## Decisions

- **Your own mark.** Each partner draws a mark once, stored per partner and shown in every board game. Until they draw one, their initial is their mark, so the first game starts at once. Drawing a mark never blocks a game, and a mark can be drawn before the partner joins.
- **Saving a mark needs a connection.** A mark is not queued like a move. A failed save keeps the drawing in the editor.
- **A bet.** Only the starter can write a bet, and only before their first move. It rides with that first move, so it is fixed from then on and the other partner sees both together. Pushes never show it.
- **The bet and the marks are end-to-end encrypted** (2026-12-14). The phone seals the bet for its game number and the move, and each mark for its owner, before anything leaves it. The server keeps the moves, dice, turns, colors and score readable, because it replays the rules and sends the pushes. A mark drawn before the partner joins stays private to its owner until it is saved again for the couple (`shareMarkDrawnBeforePairing`). The bindings are in `backend/convex/lib/boardGameProtection.ts` and `BoardProtection.swift`.
- **A hidden photo under Dots and Boxes.** When a game starts, the server picks a random photo from the couple's Memories, stories and guessed Guess my spot rounds. A round still waiting for its guess is skipped, so the board never shows a photo before the guesser sees it. The server checks the photo on every read, so a deleted or hidden source falls back to plain boxes.
- **The phone has the whole photo**, so a partner could peek in theory. Cheating is not a real risk between partners, the same reasoning as the Draw & Guess word.
- **Play style changes only the score.** The board is always head to head. "Together" hides the tally and counts the couple's finished games instead.
- **Every move counts toward the streak.** More moves in a day add nothing.
- **The App Review demo partner plays back.** A demo couple gets an auto-playing partner (`play_review_demo_turn`) that the reviewer can beat.
- **Rematch.** The partner who did not start the last game starts the next. An ending you missed shows first, then "Continue" leads to the new game.
- **Moves also go through the relay** (2026-11-15). Through Convex alone a move reached the other phone about half a second late. Convex stays the record, and a live move that Convex never takes is dropped. Showing the partner's finger over a column is left for later.
- **An answer to the partner's live move goes live at once** (2026-11-30), so in Ludo the partner never sees the die land and then waits on Convex for the pawn.
- **Ultimate Tic-Tac-Toe never zooms by itself** (2026-10-23), so the player keeps the overview. Pinch zooms in to look closely.
- **The partner's pieces are lavender.** Draw & Guess's second partner color is a pink close to the first, and on a full board the two sides were hard to tell apart. Marks are drawn in blush so both read the same on either color.

## Rules

The server stores only the list of moves, and the board, the turn and the outcome come from replaying them. Each game has the same pure rules on the server (`backend/convex/lib/<camelKind>.ts`) and the phone (`Features/Games/BoardGames/<Game>/<Game>Board.swift`), and both must agree move for move.
