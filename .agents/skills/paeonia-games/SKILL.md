---
name: paeonia-games
description: Games tab decisions. Use before any games work, and before adding or changing game, call or pairing sounds.
---

# Paeonia games

1. Read `docs/games-plan.md` before any games work. When a games decision or design changes, update it in the same change.
2. Before adding or changing game, call or pairing sounds, read `docs/game-audio.md`. The 13 melodic game and call cues are rendered by `swift ios/Scripts/melodic-sounds.swift`; other non-recorded sounds come from `ios/Scripts/app-sounds.json` through `python3 ios/Scripts/app-sounds.py`. Play them at the shared `GameSound` levels.
