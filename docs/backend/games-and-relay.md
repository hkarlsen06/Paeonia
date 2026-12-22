# Games, live relay, and map proxy

Read this before changing game functions, presence rooms, the Cloudflare relay or the OpenFreeMap map proxy. Product rules for games are in the `paeonia-games` skill.

## Games

- `lib/games.ts` holds what every game shares and never imports a game or the registry, so the import graph stays one-way.
- A game with a hidden secret returns it to the other partner only once the round is revealed or guessed. Draw & Guess is the exception: the guesser's phone gets the word, because it builds the letter tiles and picks hint letters from it.
- Games never write to `memories`. Favorites of game items are deleted with the couple's other favorites in `lib/relationshipCleanup.ts`, not through `coupleGameRows`.

## Date and question time reminders

`dateReminders.ts` and `questionTime.ts` are cron-driven pushes and not streak events. A calendar date has no zone, so each partner counts it on their own local date, and the two can get the push a day apart. The copy says what kind of day it is, such as a birthday or an anniversary (the developer, 2026-12-22), but never carries a countdown title, because the words on a lock screen belong to the couple. A person gets one date reminder a morning, the first in the order `mainDateReminder` sets.

## Live relay

`relay/` is a Cloudflare Worker that forwards messages between the two partners of one couple. Its rules are in `relay/src/room.ts`.

For an encrypted account the ticket names the couple's epoch, and the room forwards only frames sealed for it (`admitsFrame`, used in `relay/src/index.ts`). Any mutation that changes a couple's keys (epoch, device, enrollment, reset) must call `revokeLiveRooms` in `backend/convex/liveRelay.ts`.

The Worker secret `RELAY_TICKET_SECRET` must equal Convex's `PAEONIA_LIVE_RELAY_SECRET`. To rotate it, set one new value in both places (`../scripts/wrangler secret put RELAY_TICKET_SECRET` from `relay/`, and `npx convex env set`).

## Map proxy

The Us tab's map loads OpenFreeMap through the relay Worker (`relay/src/map.ts`), because Paeonia has no agreement with OpenFreeMap and Cloudflare is already a processor.

To try it locally, run `../scripts/wrangler dev --infer-origin-from-routes=false` from `relay/`. Without that flag, `wrangler dev` reports the origin as `relay.paeonia.no`, and the rewritten URLs point at production.
