# Odd Creatures (exquisite corpse)

The partners draw a creature one part at a time, each seeing only a strip of the part above, and unfold it together at the end. Norwegian "Rare skapninger". The code calls it `exquisite_corpse`. It reuses the Draw & Guess canvas, replay and history. Shared rules are in the `paeonia-games` skill.

## Why this game

- It is the one game where the surprise is shared. Neither partner knows what the figure looks like until the reveal, so both get the payoff.
- It works across time zones, because a turn is one part drawn whenever there is time.

## Decisions

- **Four parts, two each** (2026-11-14). The starter draws the head and the legs, the partner the body and the feet. The feet drawer keeps the turn and starts the next figure, so the roles swap every figure. With three parts the starter drew twice as much as the partner.
- **The next drawer sees only the bottom 12% of the part above** (`ExquisiteCorpseFold.stripFraction`). The legs and feet drawers see only the strip, not their own earlier part, as on paper.
- **The hidden part never reaches the partner's phone before the reveal**, not through a cache or a crafted request either. On Done the phone clips the drawing to the strip and uploads it as its own file. The server lets the partner read the strip at once and the full part only once the figure is finished.
- **Live shows folded paper.** The watcher sees a soft glow behind the paper where the pen moves, at coarse positions, so it shows where the partner draws and never what. Strokes that reach the strip appear as they are drawn. The game streams its own strip messages and never attaches its canvas to `WidgetLiveDrawing`, so the relay's stroke messages never carry the hidden part.
- **Ideas are optional.** A button deals hand-written ideas in the couple's game language. The idea showing at Done is saved with the part, stays hidden from the partner, and becomes the part's caption at the reveal. The feet list is mostly feet and footwear.
- **No points in either play style**, because a figure is always made together. The hub counts the couple's figures.
- **Each sent part counts toward the streak.**
- **The feet drawer names every creature** (2026-11-20), after the reveal and before drawing the next head, so the name has one writer and nobody waits on it. The phone forces the step. The server only requires that the feet drawer's reveal-seen mark carries a name, and does not refuse the next head while the creature is unnamed, because the phone queues the mark and the head under different scopes and the head can arrive first.
- **A creature's name is something the couple wrote**, so it never goes into a push or onto the lock screen.
- **The reveal is the best ten seconds of the game.** It unfolds one fold at a time and replays each part, squeezed to about 2.5 seconds, then shows the whole figure. Watching the unfold does not start the next turn. Only Continue does.
- **A guide outline sits behind the canvas** so lines meet at the neck, hips and ankles. It is never part of the drawing, so the strip, the live messages, the reveal and the history never show it.
