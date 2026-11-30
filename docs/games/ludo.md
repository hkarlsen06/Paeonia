# Ludo

Ludo runs on the board game engine (`docs/games/board-games.md`) and keeps its marks, bet, pushes and offline queue. This file covers what differs. The rules are in `backend/convex/lib/ludo.ts` and `LudoBoard.swift`, which must agree move for move.

## Why Ludo

Most couples already know it, and it is the one board game here built on luck, so a partner who loses at Four in a Row can still win it.

## Decisions

- **A real 3D board in RealityKit**, built in code with no model files, so a pawn always lands exactly on its square. No SceneKit, which is deprecated (WWDC25), and no Metal. The surfaces and the room's light come from CC0 downloads through `ios/Scripts/ludo-surfaces.swift`.
- **The board draws at 2 pixels a point at most, its lamp casts medium shadows, and the player chips are tinted cards, not glass** (2026-11-30). In a video call over the board both phones ran hot. The board was the GPU's biggest job, and the system blurred each glass chip again on every frame of it. The game's toolbar keeps its glass.
- **The die flies by a small rigid-body simulation in Swift** (`LudoDiePhysics`), not RealityKit physics. The number is picked first, and the simulation tries slightly different spins until one lands on it. It is pure math, so both phones fly the same throw.
- **Two pawns each**, half of classic Ludo, because async turns can take hours.
- **The phone rolls the die.** The roll rides inside the move, so a move can be made offline like any board game move. A partner could cheat in theory, which the board games already accept between partners.
- **A rolled die is kept** with the game number and move count, so closing the app does not give a new roll.
- **Every move is a tap** (2026-10-15). Even when only one pawn can move, it waits for a tap, because moving it by itself took the person out of the game. Only a roll with no move passes by itself.
- **A throw is a flick, never a tap**, because an accidental roll can't be taken back.
- **Pick your color** (2026-10-15). Each partner picks one of four colors at the start of each game, and both phones show the same color for the same person. Nobody waits on a pick: a partner who hasn't picked keeps their last color. The pick rides with the first move, and a pick that is the partner's current color is ignored. The other board games keep pink for me and lavender for my partner.
- **No penalty for three sixes**, because it only punishes luck. **No blocks**: two of a player's pawns on one square don't block the partner.
- **A pass ends the turn even on a 6**, so a player whose pawns wait in the home column can't keep the turn by passing sixes.
- **The 1000th move is a draw** (`LUDO_MAX_MOVES`). A real game takes one or two hundred moves. A phone picks its own rolls, so a player who keeps sending the partner home could otherwise run a game forever, and the server replays the whole move list on every move.
- **No last-turn glow**, unlike the other board games, because pawns move along a 3D track instead of landing in one place.
- **The partner's move replays only after the loading view fades.** It used to start at once, so a capture played under "Setting the table" and only the result showed.
