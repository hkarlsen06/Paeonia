# Games, live relay, and map proxy

Read this before changing game functions, presence rooms, the Cloudflare relay or the OpenFreeMap map proxy. Product rules for games are in the `paeonia-games` skill.

## Games

- A new game adds its kind to `GAME_KINDS` and a `GameBackend` to `GAME_BACKENDS`, and edits no other game. `lib/games.ts` holds what every game shares and never imports a game or the registry, so the import graph stays one-way. `scripts/check-repo-rules.mjs` checks that the relay's `ALLOWED_CHANNELS` and Swift's `GameKind` list the same kinds.
- A turn reminder marks its turn before it sends, so a turn that throws is logged and skipped instead of holding back every couple's reminders (`remindEachTurn`).
- A game with a hidden secret returns it to the other partner only once the round is revealed or guessed. Draw & Guess is the exception: the guesser's phone gets the word, because it builds the letter tiles and picks hint letters from it.
- Games never write to `memories`. Favorites of game items are deleted with the couple's other favorites in `lib/relationshipCleanup.ts`, not through `coupleGameRows`.
- Presence callers check couple access and build the room from the couple id, so a client never names a room or a user. `appPresence:get_partner_presence` returns nobody, and `memberStatus:get_partner_status` no time the partner was last in the app, unless both partners have `profiles.shows_presence` on (missing means on). Rooms time out on their own, so readers need no clock read or cron.
- A game push never carries the word, a drawing or written content. `step` is a fixed token the game picks, never content.

## Date and question time reminders

`dateReminders.ts` and `questionTime.ts` are cron-driven pushes and not streak events. A calendar date has no zone, so each partner counts it on their own local date, and the two can get the push a day apart. The copy never carries a countdown title, because the words on a lock screen belong to the couple.

## Live relay

`relay/` is a Cloudflare Worker at `wss://relay.paeonia.no/canvas`. It forwards drawing, game, call and presence messages between the two partners of one couple and stores none of them. The connection limits are in `relay/src/room.ts`.

- Rooms are Durable Objects in the EU jurisdiction. A room's id depends on the jurisdiction, so changing it moves every couple to new rooms. That is harmless, because a room holds no content, only each person's remaining send budget.
- A person's sockets share one budget, and a new socket starts where the last one stopped, so reconnecting gives nothing back.
- The ticket mutations return null while `PAEONIA_LIVE_RELAY_URL` or `PAEONIA_LIVE_RELAY_SECRET` is unset, and the app then works without the relay.
- When a socket leaves, the others hear `{"type":"left","id":…,"reason":…}`. `closed` means the app or the network closed it, and the other reasons name the room's close code (`ROOM_CLOSES`).
- When a relationship ends, `liveRelay:revoke_couple` posts a signed revocation, and the couple's rooms refuse older tickets. A failed revocation retries for about six minutes, which covers the gap while `scripts/deploy-backend` deploys Convex before the relay.
- The presence room (`<couple>:presence`) holds one socket per phone while Paeonia is in front, so the partner sees the other arrive and leave the moment the socket opens or closes, not after a Convex heartbeat times out. `appPresence:create_presence_live_ticket` returns null while either partner hides their presence, and changing the setting posts a revocation for that room only (`liveRelay:revoke_presence`). The Convex app rooms stay, for readers such as `get_partner_status`.
- A phone that loses its connection can leave a socket that never closes, so presence sockets send `ping` every 4 seconds. The runtime answers `pong` without waking the room, and the room's alarm closes a socket that has shown no sign of life for 12 seconds with 4005. For this the alarm wakes the room every 12 to 16 seconds, and only while a presence socket is open.
- The Worker secret `RELAY_TICKET_SECRET` must equal Convex's `PAEONIA_LIVE_RELAY_SECRET`. To rotate it, set one new value in both places (`../scripts/wrangler secret put RELAY_TICKET_SECRET` from `relay/`, and `npx convex env set`).

## Map proxy

The same Worker serves `https://relay.paeonia.no/map/...` (`relay/src/map.ts`). The Us tab's map loads OpenFreeMap through it, because Paeonia has no agreement with OpenFreeMap and Cloudflare is already a processor. It is a route on the relay Worker, so it needs no second domain, secret or deploy step.

- The Worker forwards no header, cookie or query string from the phone, and never hands the phone a URL outside the proxy. When OpenFreeMap fails, the app shows the Apple Maps card.
- To use another OpenFreeMap style, source or font, add it to the allowlist in `map.ts`.
- To try it locally, run `../scripts/wrangler dev --infer-origin-from-routes=false` from `relay/`. Without that flag, `wrangler dev` reports the origin as `relay.paeonia.no`, and the rewritten URLs point at production.
