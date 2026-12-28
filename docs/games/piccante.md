# Piccante

Each partner hides one chili in a shared chocolate box, and partners take turns biting. Every chili burns, your own included, and whoever bites one loses.

- While the box size is open, nobody owes a move, so there is no turn badge, wait or reminder.
- Your Move on the Lock Screen counts a hide or a bite that waits for the person, and nothing while a bite is still unopened.
- Hiding can carry a note about what the partner owes if they lose. Each person sees only the note their partner wrote: the loser reads the winner's as the one that counts, and the winner reads the loser's as what they escaped.
- **A refused chili waits out a lapse of premium.** The shared game leaves the phone, and the tile and note stay for the same couple (`hideSharedGame`), as in Story Chain.
- **A sniff is invisible to the partner**, who sees only the pick, like any other (2026-11-26, the developer's decision).
- **The sniff's answer card shows only until the bite that ends that turn** (2026-11-30, the developer's call). A card that stayed all game was in the way.
- Hiding and every bite count toward the streak.
- **For an encrypted couple the server never learns where a chili is before the bite that finds it** (2026-12-14). Each hider commits to every tile and seals one opening per tile, and the server checks the openings against the commitments to settle the bite. Notes always travel sealed and padded, so nobody but the partner learns whether one was written. The server still sees box sizes, bite and sniff tiles, who sniffed, and every outcome.
- Starting encryption on a round with an older unencrypted hide opens a fresh box and keeps the wins.
- A round that stops during the upgrade or after key loss has no reveal. Each player can download their own hidden chili and note. A choice that was already encrypted still needs its original key.
- The last unseen result survives a rematch.

## Shared sound timing

- Both phones estimate their clock offset from the server and crunch at the server's playback time for the bite, so the two phones crunch together. The burn, the chili reveal and the note follow at fixed offsets from that deadline, as absolute times, so local delays do not add up. Network delay can still make the phones differ slightly.
- Moves older than two seconds, and bites without a clock sample, replay locally.
- The burn is the Wilhelm scream, at the developer's request (2026-11-22). Sources are in `docs/features/sound-sources.md`.
