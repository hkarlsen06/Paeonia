# Piccante

Piccante is the eleventh game. Each partner hides one chili in a shared chocolate box. Partners alternate bites. Every chili burns, including your own, and the person who bites one loses.

## Rules and decisions

Either partner may choose a 3 by 3, 4 by 4 or 5 by 5 box. Whoever commits the choice becomes the starter and hides first. Opening the game assigns no turn. While choosing, both partners see the size choices, nobody owes a move, and there is no turn badge, turn wait or reminder. An unseen previous result still waits to be opened. A competing size choice fails on its stale version and refreshes the chosen box. The second hider bites first. Both chilis may share a chocolate. Hiding optionally includes a single-line note about what the partner owes if they lose. Input removes control characters and caps the note at 60 Unicode scalars. The counter appears at 50 scalars. Empty means no note. A confirmed hide cannot change.

Your placed chili and your hiding selection have a dark circular chili badge with a gold rim, plus a gold outline around the chocolate. The badge keeps its contrast over every illustrated variety and stays at least 34 points wide on the 5 by 5 box. Only your own hidden chili appears before the result.

A tap selects and lifts a chocolate. Bite confirms it. The nine illustrated varieties use one deterministic assignment for both artwork and spoken names. Once per game, before biting on their turn, a person may sniff an uneaten chocolate other than their own chili. Only they learn the answer. Norwegian uses "Lukt på en".

The finishing bite swaps in the burned piece with a short shake, a haptic and the burn sound. About 0.4 seconds later, both chilis and their round owner avatars fade in. After another 0.24 seconds, the note and result actions slide up. The board keeps its size and the screen scrolls. Shared positions use the same "You both picked the same one!" headline for both people and a "Same one!" celebration. Reduce Motion shows the settled reveal. Each person sees only the note their partner wrote. The loser reads the winner's note as the note that counts. The winner reads the loser's note as what they escaped. If the partner wrote no note, no note card appears. This also applies to game-chat results and developer scenarios.

Either person may request a rematch. The previous nonstarter is the suggested chooser, but either person may choose and become the next starter. Keep the last unseen result through a rematch. Against each other shows lifetime wins. Together shows lifetime completed games. Hiding and each bite count toward the couple streak.

## Artwork and sound

The whole board pieces are `GameHubPiccanteHeart`, `GameHubPiccanteDrizzle`, `GameHubPiccanteNut`, `GameHubPiccanteGoldDrizzle`, `GameHubPiccanteWhiteTruffle`, `GameHubPiccanteRosette`, `GameHubPiccantePraline`, `GameHubPiccanteLavenderStripes` and `GameHubPiccanteFlower`. Eaten and burned tiles use `GameHubPiccanteWrapper` and `GameHubPiccanteBurned`. The chocolate PNGs have a 450-pixel longest side. `GameHubPiccanteChili` is a 96 by 88 transparent sticker, generated with the illustration skill and checked on plum at marker size. The wrapper is square, and the chocolate aspect ratios are between 0.980 and 1.009. They display at less than 150 points. The illustration skill's alpha and fringe checks pass for all eleven. The board draws only the tray and game-state overlays around those images.

The chosen second hub candidate imports at 900 by 622 pixels, aspect 1.447. Its 600-pixel canvas width puts its lower edge at 640. The warm beat sits over the front-right chocolate near 0.80 across and 0.70 down. Three separate tutorial stickers show the tucked note, the bitten chili and the sniff. All cutouts pass the illustration checker and were inspected on plum.

## Sounds

Piccante's sounds come from `ios/Scripts/app-sounds.json` like every other app sound ([the game audio standard](../game-audio.md)). The bites are five takes of earshot's `apple/bite`, the burn is `fire/whoosh` cut to 1.2 seconds, the lift a paper swipe, the sniff a short inward breath, the hide a drawer pushed shut and the Same one chime a rising marimba arpeggio.

Each confirmed bite carries a server playback time 0.9 seconds after acceptance. Both phones estimate their clock offset with a timed server request and play the crunch at that deadline. The game number and bite ordinal select the same one of five takes at the shared event level. Bite taps give an immediate haptic but wait for confirmation before playing audio. Burn uses the event level, 0.32 seconds after the crunch, followed by the chili reveal at 0.72 seconds and the note at 0.96 seconds. These stages use absolute deadlines so local delays do not accumulate. A late update catches up immediately.

Moves older than two seconds replay locally for someone returning later. Network delivery beyond the scheduled start and unequal request latency can still cause audible differences.

Lift, successful private sniff and queued hide use the interaction level. The Same one chime uses the event level when its reveal appears. Reduce Motion skips historical replay and staged reveals, while confirmed live bites keep their scheduled crunch. Clock sampling runs independently of replay and retries after failure. Without a clock sample, bites replay locally with 0.32 seconds between them. The audio session stays ambient. The silent switch mutes game sounds. A partner's lift over this person's chili still plays only its heartbeat haptic.
