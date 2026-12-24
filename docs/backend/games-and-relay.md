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

A ticket opens one socket, and a room limits how often one person connects (`admitConnect` in `relay/src/room.ts`). The app asks Convex for a new ticket before every connect, and Convex puts a random `n` in each, so no two tickets are the same. `LIVE_TICKET_TTL_MS` in `backend/convex/lib/liveTicket.ts` and `TICKET_TTL_MS` in `relay/src/ticket.ts` must be the same number, because the relay uses it to tell which tickets a revocation predates. `scripts/check-repo-rules.mjs` checks it.

The relay holds no key, so its gate checks a frame's shape and the phones check its signature. `docs/backend/encryption.md` lists what the relay can still do to a couple.

The Worker secret `RELAY_TICKET_SECRET` must equal Convex's `PAEONIA_LIVE_RELAY_SECRET`. To rotate it, set one new value in both places (`../scripts/wrangler secret put RELAY_TICKET_SECRET` from `relay/`, and `npx convex env set`).

## Map proxy

The Us tab's map loads OpenFreeMap through the relay Worker (`relay/src/map.ts`), because Paeonia has no agreement with OpenFreeMap and Cloudflare is already a processor.

The proxy asks OpenFreeMap for the tile build its tile list names and the sprite its style names. It answers a tile or a sprite under any other name with that one, because a phone keeps the tile list and style it loaded while the map is open, and OpenFreeMap answers a tile under any build name. The phone keeps such an answer for ten minutes. While the proxy cannot read the tile list or the style, it asks OpenFreeMap for the name the phone sent, so the map keeps loading and invented names get through until the file is readable again. Every answer has a content type the proxy chose.

`MAP_LIMITER` allows one caller 600 requests a minute. Cloudflare counts it by address at each of its locations, and the count is approximate, so it slows one caller and does not cap the Worker's requests in total. Nothing in this repository limits requests to `/canvas`, `/status` or `/revoke` before the Worker runs. That takes a rate limiting rule on the `paeonia.no` zone in Cloudflare, which is a deployment setting.

To try it locally, run `../scripts/wrangler dev --infer-origin-from-routes=false` from `relay/`. Without that flag, `wrangler dev` reports the origin as `relay.paeonia.no`, and the rewritten URLs point at production.
