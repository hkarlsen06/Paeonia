---
name: paeonia-games
description: Games tab decisions. Use before any games work, and before adding or changing game, call or pairing sounds.
---

# Paeonia games

This file holds what every game shares. Each game's own decisions are in `docs/games/<game>.md`. Backend seams, presence rooms and the relay are in `backend/docs/games-and-relay.md`. Hub card pictures follow `docs/games/hub-artwork.md`. When a games decision changes, update the file that owns it in the same change.

Agents wrote these decisions, and the developer has not reviewed them. Treat each one as the current default, not a ruling: change it when the experience or the code gives a better reason, and name the change in your reply.

## Product

- Games are part of the subscription. There is no per-game unlock.
- Ship fewer games rather than thin ones. Check a new game against the quality bar below before building it.
- Games have no streak of their own. Each game doc says which action counts toward the couple's streak.
- Nothing forfeits on a timer. An async game waits as long as it needs, following the forgiving-streak rule in `paeonia-product`.
- Scores grow forever, with no seasons. The server keeps every total in both play styles, so switching style loses nothing.
- A game whose design includes live play ships live in its first version.
- Games never save to Memories. A creative game keeps its own history, where each partner can privately star rounds. Board games keep every finished game with its moves.
- Finished creations take emoji reactions. Unlike a star, the partner sees a reaction, and a first reaction sends one gentle push.
- Finished drawings, creatures and stories can be shared outside the app, naming each drawer by `GamePlayer.sharedName`.
- Dropped: Touch (too thin), air hockey (needs both phones side by side, and Paeonia is for couples who are apart), Battleship with date ideas. Not built: Reaction duel. Deferred as expensive: chess (needs a rules engine) and a Wordfeud-style word game (needs licensed English and Norwegian dictionaries).

## Quality bar

1. Fun within 30 seconds. The first turn teaches by playing. A game that can't teach that way also gets illustrated "How to play" cards.
2. Works apart. Partners are often in different time zones, so every game works async. A live game also works with only one partner online.
3. Only in Paeonia. GamePigeon already has the classic board games in iMessage. A game earns its place with the drawing canvas, the couple's shared context, or Memories.
4. A designed reveal. The moment a partner sees the other's move gets the most care for timing, haptics and animation.
5. Hand-written content (see "Game content").
6. Ends gently. No abandoned games, no guilt, no punishment for slow replies.

## Settings, presence and notices

- Play style and game language are couple settings. A game reads them from the overview and never asks. Every word list uses the game language, whatever each phone's app language is.
- The Us tab shows one game card, for the game the partner has open, above today's questions, because a partner waiting in a game is the one thing not to miss.
- The partner's game Live Activity starts whenever they open a game, also on days the couple is together, because it is how you see that they opened a game and whose turn it is. It names the game and whose turn it is, never a move.
- Game screens draw no presence ring. The partner's floating avatar shows presence.
- Every game asks `PartnerPlace` whether the partner is in it, so the game never disagrees with the avatar. The app's presence room comes first, and the game's own room counts only when it can't say. Board games and Piccante gray the partner's portrait and put "Away" under the name.
- Game notices use the shared bottom glass banner.
- Queued moves show no offline reassurance line. A failed send on a working connection keeps its warning and retry.
- Result buttons name the partner's next action, such as "Continue · Robin is waiting".

## Game chat

- Each game type has one ongoing chat, opened over the game rather than by switching to Chats.
- The app shows the swipe up instead of explaining it, at most once a day.
- A game chat opened from another tab also opens over its game on the Games tab. Closing it leaves the person on the game, because jumping straight back to Chats looked like a crash (the developer, 2026-11-25).
- Game chats show a miniature of the visible game, never a hidden answer.

## Architecture

- Convex owns the state of every game. The relay carries what never needs saving, such as strokes and finger positions. It also previews board game moves and Ludo rolls the moment they are made, and Convex records them. Turns, scores, hidden information, history and pushes go through Convex. Simultaneous-reveal games use Convex alone.
- Hidden information never reaches the other phone. Each kind returns a per-user projection of its state, never the whole row.
- A push names the game and that it is your turn, never the move, a drawing or written content.
- Clear a game's local cache in `LocalPrivacyPurgeService`.

## Adding a game

- Draw & Guess is the worked example for every seam.
- Reuse `ios/PaeoniaApp/Features/Games/Shared/` instead of copying code.
- A game owns its iOS folder, tests, backend module, tables and design doc. Shared files take small additions at the registry points. Do not change Draw & Guess except to move reused code into `ios/PaeoniaApp/Features/Games/Shared/` with its behavior unchanged. Ask the developer before a real change to a shared seam.
- Conflicts at the registry points and in `Localizable.xcstrings` are two lists growing. Keep both sides and merge the String Catalog by key. For anything more, stop and ask.

## Game content

Word lists, topics, openings, dare words and ideas follow these rules. Each game doc adds only its own.

- Written by hand for each language. Norwegian is not a translation of English and can use Norwegian things, such as brunost or a fjord.
- Every item makes sense to a 16-year-old and, for drawing games, is drawable.
- No slurs, no words with a crude second meaning, no words most people don't know. A native speaker reads every item before it ships.
- Content written in Paeonia's voice follows `.agents/skills/paeonia-questions/writing.md`, so it never sounds as if the partner wrote it.

## Accessibility

- Shape composition and authored descriptions do not make freehand drawing recognizable to blind players. The gate is in `docs/accessibility-report.md`.

## Before launch

- A native speaker reads the Consensio topics, the Odd Creatures ideas, the Mind Meld "Surprise me" words, and the Story Chain Norwegian openings and dare words. Story Chain words worth a second look: "pulk", "akebrett", "geitost", "rømmegrøt", "agurk", "troll", "saks".
- A trademark check on the name Consensio.
- The Odd Creatures hub strip (`GameHubExquisiteCorpseStrip`) still shows three panels. It needs a four-panel picture with legs, made with `paeonia-illustrations`.

## Sounds

Before adding or changing any sound, read `docs/game-audio.md`.
