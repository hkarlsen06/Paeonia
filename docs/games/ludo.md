# Ludo

Runs on the board game engine (`docs/games/board-games.md`). Most couples know it, and it is the one board game built on luck, so a partner who loses at Four in a Row can still win it.

- **A real 3D board in RealityKit**, built in code with no model files, so a pawn lands exactly on its square. SceneKit is deprecated (WWDC25), and a custom Metal renderer costs too much.
- **The board draws at 2 pixels a point at most, its lamp casts medium shadows, and the player chips are tinted cards, not glass** (2026-11-30). In a video call over the board both phones ran hot. The board was the GPU's biggest job, and the system blurred each glass chip again on every frame of it.
- **The die flies by a small rigid-body simulation in Swift** (`LudoDiePhysics`), not RealityKit physics, so both phones fly the same throw.
- **Two pawns each**, half of classic Ludo, because async turns can take hours.
- **The phone rolls the die**, and the roll rides inside the move, so a move can be made offline. A partner could cheat in theory, which the board games already accept between partners.
- **Every move is a tap** (2026-10-15). Even when only one pawn can move, because moving it by itself took the person out of the game.
- **A throw is a flick, never a tap**, because an accidental roll can't be taken back.
- **Each partner picks a color** at the start of each game. The other board games keep pink for me and lavender for my partner.
- **No penalty for three sixes**, because it only punishes luck. **No blocks.**
- **A pass ends the turn even on a 6**, so a player whose pawns wait in the home column can't keep the turn by passing sixes.
- **A game that runs too long is a draw** (`LUDO_MAX_MOVES`). A phone picks its own rolls, so a player who keeps sending the partner home could otherwise run a game forever, and the server replays the whole move list on every move.
- **The partner's move replays only after the loading view fades.** It used to start at once, so a capture played under "Setting the table" and only the result showed.
