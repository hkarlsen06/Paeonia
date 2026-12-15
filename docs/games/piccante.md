# Piccante

Each partner hides one chili in a shared chocolate box. Partners take turns biting. Every chili burns, your own included, and whoever bites one loses. Shared rules are in the `paeonia-games` skill.

## Decisions

- Either partner picks the box size. Whoever commits it becomes the starter and hides first. While the size is open, nobody owes a move, so there is no turn badge, wait or reminder.
- The second hider bites first. Both chilis may sit in the same chocolate, and the result then says "You both picked the same one!" to both.
- Hiding can carry a one-line note about what the partner owes if they lose. Each person sees only the note their partner wrote: the loser reads the winner's note as the one that counts, and the winner reads the loser's as what they escaped. Without a note there is no note card.
- Before the result, a phone shows only its own chili.
- Once per game, on their turn, a player may sniff the chocolate they picked instead of biting it, unless it is their own chili. Only they learn the answer. The partner never learns a sniff happened. They see only the pick, like any other (2026-11-26, the developer's decision).
- The sniff's answer card shows only until the bite that ends that turn. After that, the tile's private mark is the only trace, because a card that stayed all game was in the way (2026-11-30, the developer's call).
- Hiding and every bite count toward the streak.
- For an encrypted couple, the server never learns where a chili is before the bite that finds it (2026-12-14). Each hider commits to every tile and seals one opening per tile. The server hands out a tile's openings once it is bitten, and the partner's opening for one's own sniff. Either phone then sends both openings, and the server checks them against the commitments to settle the bite. Notes always travel sealed and padded, so nobody but the partner learns whether one was written. The server still sees box sizes, bite and sniff tiles, who sniffed, and every outcome.
- When a round has an older unencrypted hide, starting encryption opens a fresh box and keeps the wins. A box with nothing hidden can continue. Finished rounds keep their result.
- A round that stops during the upgrade or after key loss has no reveal. Each player can download their own hidden chili and note. Earlier choices are encrypted with the owner's personal key when that player imports. A choice that was already encrypted still needs its original key.
- Either partner can start a rematch. The last non-starter is suggested to choose, but either may choose and become the starter. The last unseen result survives a rematch.

## Shared sound timing

- Each confirmed bite carries a server playback time shortly after acceptance. Both phones estimate their clock offset from the server and play the crunch at that deadline, so the two phones crunch together. A bite tap gives a haptic at once but waits for confirmation before its sound. The game number and bite count pick the same recording on both phones.
- The burn, the chili reveal and the note follow at fixed offsets from that deadline, as absolute times, so local delays do not add up. Network delay and unequal request latency can still make the phones differ slightly.
- Moves older than two seconds replay locally for someone who returns later. Without a clock sample, bites replay locally.
- The burn is the Wilhelm scream, at the developer's request (2026-11-22). Its sources and those of the other recorded sounds are in `docs/features/sound-sources.md`.
