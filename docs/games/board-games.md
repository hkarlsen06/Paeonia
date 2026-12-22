# Board games

Four in a Row, Dots and Boxes and Ultimate Tic-Tac-Toe share one turn engine. Ludo runs on it too (`docs/games/ludo.md`). The server stores only the move list and replays it, so the rules exist twice, in `backend/convex/lib/<camelKind>.ts` and in each game's `<Game>Board.swift`, and must agree move for move.

GamePigeon already has all three in iMessage. They earn a place with the twist: each partner's hand-drawn mark, a bet, and a photo of the two of you that the Dots and Boxes boxes uncover.

- **A mark is never queued like a move.** A failed save keeps the drawing in the editor.
- **The first board game asks for a mark** (2026-12-20). Someone without one gets the canvas before the game opens, once per phone, also when their first game was not a board game. "Use my initial" or closing the canvas opens the game, and the pieces show the person's initial until they draw a mark from the board's menu or Game settings. The step was dropped on 2026-12-13 and came back at the developer's request.
- **The mark canvas is the drawing games' canvas without colors** (2026-12-22). It has the pen, paint bucket, eraser and size slider from `GameDrawingTools`. Each board tints the mark to suit its pieces, so only the shape is kept, and the canvas draws in the color of the person's pieces.
- **The bet and the marks are end-to-end encrypted** (2026-12-14). The server stays able to replay the rules and send pushes, so moves, dice, turns, colors and score stay readable. The bindings are in `backend/convex/lib/boardGameProtection.ts` and `PaeoniaShared/Encryption/BoardProtection.swift`.
- **Dots and Boxes skips a Guess my spot round still waiting for its guess**, so the board never shows a photo before the guesser sees it.
- **The phone holds the whole photo**, so a partner could peek. Cheating is not a real risk between partners, the same reasoning as the Draw & Guess word.
- **Play style changes only the score.** The board is always head to head.
- Every move counts toward the streak.
- **Moves also go through the relay** (2026-11-15). Through Convex alone a move reached the other phone about half a second late. A live move that Convex never takes is dropped. A partner's finger over a column is left for later.
- **An answer to the partner's live move goes live at once** (2026-11-30), so in Ludo the partner never sees the die land and then waits on Convex for the pawn.
- **At the accessibility text sizes only a tap plays** in Four in a Row and Dots and Boxes (2026-12-22). The screen scrolls there and the board fills most of it, so a swipe meant to scroll used to play a move.
- **Ultimate Tic-Tac-Toe never zooms by itself** (2026-10-23), so the player keeps the overview.
- **The partner's pieces are lavender.** Draw & Guess's second partner color is a pink close to the first, and on a full board the two sides were hard to tell apart.
