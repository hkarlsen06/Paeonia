import { HOUR, MINUTE, RateLimiter } from "@convex-dev/rate-limiter";
import { components } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import type { MutationCtx, QueryCtx } from "../_generated/server";
import { fail } from "./errors";

/**
 * Every rate limit, keyed by the Paeonia user id. Content limits sit far above
 * what a couple does, and their capacity lets a phone that was offline for days
 * send its whole backlog at once (a chat message holds up to 4 photos, a memory
 * up to 5 per partner).
 */
export const LIMITS = {
  // Every public mutation takes one, whatever it does (`lib/functions.ts`). Keyed by the Clerk user
  // id. Ten a second is far above an open app with its heartbeats, and the capacity lets a phone
  // that was offline send its backlog at once. The bucket is split into 20 rows, so parallel calls
  // of one account rarely write the same one. On a local backend, bursts of 30 and 60 parallel
  // calls all succeeded, the slowest in 0.17 s and 0.46 s. Do not apply its updates
  // asynchronously: on 2026-11-25 the limiter's background worker had scheduled 270,000 jobs in
  // four days, and Convex's cleanup of finished jobs then stalled the whole SQLite backend for 3 s
  // several times a minute.
  anyMutation: { kind: "token bucket", rate: 600, period: MINUTE, capacity: 600, shards: 20 },
  // A new `client_operations` row (`runClientOperation`), which the server keeps for 30 days. A
  // replay inserts nothing and is free. A write refused by its own bucket rolls back its row, so the
  // most an offline phone can send at once is about the sum of the content buckets' capacities
  // below, with two rows per photo (the upload and its finalize): about 1,700. A lively day with
  // chats, games and memories makes a few hundred an hour. Without it, any write the app makes
  // before the paywall could add 600 rows a minute.
  clientOperation: { kind: "token bucket", rate: 2000, period: HOUR, capacity: 2000, shards: 10 },
  // 30 invite code tries per user in ten minutes, and 10 failed tries of one code.
  // `pairing.ts` consumes them in `recordAttempt`.
  pairingInviteAttempt: { kind: "token bucket", rate: 30, period: 10 * MINUTE },
  pairingInviteCodeFailure: { kind: "token bucket", rate: 10, period: 10 * MINUTE },
  // Codes that could not be joined, per user and day. A code has 32^6 values, so the misses an
  // account may make bound how many couples a guesser can reach. Nobody mistypes a code 20 times a day.
  pairingInviteMiss: { kind: "token bucket", rate: 20, period: 24 * HOUR, capacity: 20 },
  pairingInviteCreate: { kind: "token bucket", rate: 30, period: HOUR },
  threadMessage: { kind: "token bucket", rate: 600, period: HOUR, capacity: 300 },
  // Opening, keeping or reporting a screenshot of a view-once message. A phone that was offline
  // sends the actions for every message it opened meanwhile.
  viewOnceAction: { kind: "token bucket", rate: 300, period: HOUR, capacity: 150 },
  // An ask to talk sends the partner an alert. One person has one open at a time (talk.ts).
  talkAsk: { kind: "token bucket", rate: 12, period: HOUR, capacity: 6 },
  memoryCreate: { kind: "token bucket", rate: 100, period: HOUR, capacity: 100 },
  storyPost: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  noteSet: { kind: "token bucket", rate: 60, period: HOUR, capacity: 60 },
  letterSend: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  letterEdit: { kind: "token bucket", rate: 60, period: HOUR, capacity: 60 },
  // Edits to shared things: a memory's title, date, place, notes and photos, photo and drawing
  // descriptions, visits and countdowns. Each one reruns the partner's open screens. Tidying a
  // whole trip's memories takes a few dozen, and the capacity covers an offline phone's backlog.
  contentEdit: { kind: "token bucket", rate: 300, period: HOUR, capacity: 300 },
  // Loud alerts to one phone, keyed by the device id (`insertNotificationOutbox`). An alert past it
  // still arrives with its badge, but without sound, so a partner who sends hundreds of messages,
  // drawings or reactions an hour cannot keep the phone ringing. A lively chat stays well under it.
  loudAlert: { kind: "token bucket", rate: 120, period: HOUR, capacity: 60 },
  // Putting a photo on the partner's widget, or taking it off. Each send pushes the partner's widget,
  // and WidgetKit gives a phone a small daily push budget.
  widgetPhoto: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  // Problem reports from the You tab. Each one alerts the admins and waits in their inbox. Someone
  // reporting a run of bugs in one sitting stays under it.
  problemReport: { kind: "token bucket", rate: 10, period: HOUR, capacity: 10 },
  // One upload URL from `create_pending_media_upload`, replays included, because a URL takes files
  // of any size until it runs out, and an unused upload stays in storage for hours. A chat message
  // holds 4 files and a memory 5 per partner, so 300 covers a long offline backlog.
  mediaUpload: { kind: "token bucket", rate: 300, period: HOUR, capacity: 300 },
  // Profile photo upload URLs, the one upload an account without a subscription can make. A person
  // picks a new photo a few times a year, and maybe retries a few times in one go.
  profilePhotoUpload: { kind: "token bucket", rate: 10, period: 24 * HOUR, capacity: 10 },
  // Bytes a person stores through `finalize_media_upload`, counted per byte. 2 GiB is a day with 200
  // photos and 20 videos, or 25 three-minute videos added to old memories at once. It sets how fast
  // an account nears `MEDIA_STORAGE_LIMIT_BYTES` (`lib/mediaStorage.ts`), the ceiling on what it keeps.
  mediaBytes: { kind: "token bucket", rate: 2 * 1024 ** 3, period: 24 * HOUR, capacity: 2 * 1024 ** 3 },
  // Signed `/media` links, counted per started MiB of the file, because each use pulls the file from
  // storage through the server. The app asks for one per file it has not saved yet and keeps the
  // file, so a new phone that scrolls through two years of memories and chats asks for about 2,000
  // photos of under a MiB, and the capacity takes that in one sitting. A file costs at most 10
  // (`mediaLinkCost` in `media.ts`), so 200 videos fit too. The Memories grid asks for many at
  // once, so it is split into shards like `anyMutation`.
  mediaLink: { kind: "token bucket", rate: 1800, period: HOUR, capacity: 2000, shards: 10 },
  // One call per batch of Home heart taps, so a person tapping for a minute uses a few.
  heartsSend: { kind: "token bucket", rate: 120, period: HOUR, capacity: 60 },
  contentReport: { kind: "token bucket", rate: 10, period: HOUR, capacity: 10 },
  // "Download my data" builds a copy of everything, so it is limited to a few a day.
  dataExportRequest: { kind: "token bucket", rate: 3, period: 24 * HOUR, capacity: 3 },
  // Live Activity tokens and the ends a phone reports. A phone sends a few per launch and per game session.
  liveActivity: { kind: "token bucket", rate: 120, period: HOUR, capacity: 60 },
  // A new position for the partner's map. An open app sends one for each 25 m move and one a minute
  // while standing still. GPS gives at most one fix a second, so a drive with the app open uses
  // about one a second.
  locationUpdate: { kind: "token bucket", rate: 3600, period: HOUR, capacity: 120 },
  // The battery for the partner. A phone sends a report for each 5 points or change of charging, a
  // few an hour, and while the partner has the app open with them, one a minute and one for each
  // point it moves, which a fast charge makes about 150 an hour. An iPad's report that loses to the
  // phone's is refused before it counts.
  statusReport: { kind: "token bucket", rate: 240, period: HOUR, capacity: 60 },
  // A silent push that asks the person's phone for its battery, keyed by the person woken. Apple asks
  // for no more than two or three silent pushes an hour, and iOS holds back an app's pushes when it
  // gets more.
  batteryWake: { kind: "token bucket", rate: 2, period: HOUR, capacity: 1 },
  // A WeatherKit lookup of the person's weather, keyed by that person. One per five minutes, as often
  // as two people in the app together ask, which also stands for a lookup still running and spaces out
  // the tries after one failed.
  weatherLookup: { kind: "token bucket", rate: 12, period: HOUR, capacity: 1 },
  // One bucket for the whole server (`requestWeatherLookup`). Apple's membership includes 500,000
  // WeatherKit calls a month, about 690 an hour.
  weatherKitApi: { kind: "token bucket", rate: 600, period: HOUR, capacity: 100 },
  // A push token the account has not registered before, for the app or its widget. A phone gets a
  // new one after a reinstall or a restore, so a person uses a few a year. Without it an account
  // could add device rows without end, and every push to it would go to all of them.
  pushDeviceRegister: { kind: "token bucket", rate: 20, period: 24 * HOUR, capacity: 20 },
  // A game screen's heartbeat. An open screen sends one every 30 seconds. Hopping between games
  // moves the partner's Live Activity with an alert each time, so the hops need a ceiling.
  gamePresence: { kind: "token bucket", rate: 600, period: HOUR, capacity: 120 },
  // "Start over" in Mind Meld, which ends the game in play and makes a new one each time.
  mindMeldRestart: { kind: "token bucket", rate: 60, period: HOUR, capacity: 30 },
  // `sync_sign_in_methods` asks Clerk with the server's key on every call, and Clerk limits how
  // often that key may ask. The app tries up to 3 times after a link or unlink, and once on a launch
  // while an earlier change has not reached the server (`SignInMethodsServerSync`). A refused try
  // stays on the phone for the next launch. Keyed by the Clerk user id.
  signInMethodsSync: { kind: "token bucket", rate: 6, period: HOUR, capacity: 3 },
  // `verify_purchase` and `redeem_streak_restore` ask Apple's App Store Server API with the app's key
  // on every call, up to three requests each. The app verifies a purchase when it happens, one per
  // subscription product on a restore (two at most), and an unfinished or renewed transaction on a
  // launch or when the streak sheet opens, a few in a day. A refused one stays unfinished in
  // StoreKit, and the app sends it again later (`PaeoniaStoreKitService`).
  purchaseVerify: { kind: "token bucket", rate: 10, period: HOUR, capacity: 5 },
  // One bucket for the whole server (`consumeGlobalRateLimit`) next to `purchaseVerify`, so accounts
  // at their own limits cannot send Apple unbounded requests with the app's key. Honest use is about
  // one call per purchase, so this fits 3,000 new subscriptions an hour. Only a transaction Apple
  // signed with the caller's account token, or a subscription the caller may adopt, takes from it
  // (`take_app_store_request`). A buyer refused
  // here loses nothing: Apple's server notification records a subscription through its app account
  // token, and the app keeps the transaction unfinished, a streak restore included, and sends it
  // again on the next launch.
  appStoreApi: { kind: "token bucket", rate: 3000, period: HOUR, capacity: 300 },
  // Verifications of one subscription whose account token no live account holds, keyed by its
  // environment and original transaction id. That is a subscription whose buyer deleted their
  // account and signed up again (`adoptOrphanedSubscription`). The new account verifies it a few
  // times a day like any other, and accounts that replay one such transaction share this budget.
  orphanedPurchaseVerify: { kind: "token bucket", rate: 10, period: HOUR, capacity: 5 },
  // One bucket for the whole server for `POST /apple/server-notifications`, which anyone can call.
  // Each body shaped like Apple's starts a Node action that checks its signature. Apple sends a few
  // notifications a month per subscriber and retries them, so this fits far more than real traffic.
  // A refused one gets 429, and Apple sends it again over the next three days.
  appleServerNotification: { kind: "token bucket", rate: 3600, period: HOUR, capacity: 600 },
  // One bucket for the whole server for `sync_sign_in_methods`' calls to Clerk's Backend API with
  // the server's key. Only an account with a Paeonia row takes from it. When it is empty the app
  // keeps the sync for its next launch.
  clerkApi: { kind: "token bucket", rate: 1200, period: HOUR, capacity: 120 },
  // The Clerk lookup and delete of `delete_account`, two requests per attempt, in a server-wide
  // bucket of their own so sign-in syncs cannot use it up. It fits 60 deletions at once and 600 an
  // hour. When it is empty the deletion goes on and the queued job deletes the Clerk user.
  clerkAccountDeletion: { kind: "token bucket", rate: 1200, period: HOUR, capacity: 120 },
  // `delete_account` calls Clerk, Apple and PostHog until the deletion completes. A person taps
  // delete once, and the app retries a failure once or twice. Keyed by the Clerk user id.
  deleteAccountAttempt: { kind: "token bucket", rate: 5, period: HOUR, capacity: 5 },
  // Saying yes to usage statistics. Each yes allows one more no, which deletes the person in
  // PostHog. People change their mind a few times at most, and the phone sends only its newest answer.
  usageSharingOptIn: { kind: "token bucket", rate: 10, period: 24 * HOUR, capacity: 10 },
  // A new start date for the couple, which writes a sync event for both members and deletes the
  // recaps. People set it once and fix a typo or two.
  coupleStartedOn: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  // A correction request, which pushes every admin. A person has one open at a time anyway.
  correctionRequest: { kind: "token bucket", rate: 3, period: 24 * HOUR, capacity: 3 },
  // Saving or removing a board game mark, up to 64 KB that the partner's phone downloads each time.
  // A person saves one from the mark editor now and then, so a few dozen an hour is plenty.
  boardGameMark: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  // A new call that rings the partner's phones with a VoIP push and leaves a row in the chat. Ten in
  // a row covers redialing after drops on a train or calling again and again to wake a partner, and
  // then one every 3 minutes still stops a ringing loop. Moving or rejoining a call and answering
  // take from `callJoin` instead.
  callRing: { kind: "token bucket", rate: 20, period: HOUR, capacity: 10 },
  // `start_call` that answers the partner's ringing call, or moves or rejoins a call of the caller's.
  // Each one rewrites the call row that both phones watch. A dropped call that comes back a few
  // times uses a handful.
  callJoin: { kind: "token bucket", rate: 60, period: HOUR, capacity: 20 },
  // A callee phone reporting that it showed the ring (`calls:ring_reached`). Every phone of the
  // person sends one per ring, and only the first writes. A person has a few phones, and a loop of
  // rings is already stopped by `callRing`.
  callRingReached: { kind: "token bucket", rate: 120, period: HOUR, capacity: 30 },
  // A join of a presence room (`setPresent`): the app opening, a game screen, a chat screen or the
  // first keystroke of a message. Each one reruns the partner's presence queries. A heartbeat that
  // keeps someone in a room is free. A lively chat starts typing a few hundred times an hour.
  presenceJoin: { kind: "token bucket", rate: 1800, period: HOUR, capacity: 300 },
  // A changed play style or game language. A language change redraws the words and topics on offer.
  // A couple sets them once and changes them now and then.
  gameSettings: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  // Game invites across every game. Past it an invite is still saved and shown, without the push.
  // An honest invite goes out a few times a day, and one game allows one every 15 minutes anyway.
  gameInvitePush: { kind: "token bucket", rate: 6, period: HOUR, capacity: 4 },
  // Relay tickets for the live drawing, the games and calls. The app asks for one each time it
  // connects, and again after every drop, which a train ride can make a few hundred times an hour.
  liveTicket: { kind: "token bucket", rate: 600, period: HOUR, capacity: 120 },
} as const satisfies Record<string, TokenBucket>;

export const rateLimiter = new RateLimiter(components.rateLimiter, LIMITS);

export type RateLimitName = keyof typeof LIMITS;

/**
 * Takes one from the user's `name` bucket, or fails with
 * `53300 too many requests: <name>` when it is empty. Call it inside the
 * `runClientOperation` callback, so a replay of a stored write costs nothing and
 * a refused write rolls back with the mutation. The app keeps a write refused
 * with `53300` and sends it again later.
 */
export async function consumeRateLimit(ctx: MutationCtx, name: RateLimitName, userId: string, count = 1): Promise<void> {
  const { ok } = await rateLimiter.limit(ctx, name, { key: userId, count });
  if (!ok) fail("53300", `too many requests: ${name}`);
}

/** Like `consumeRateLimit`, for a bucket the whole server shares (`appStoreApi`, `clerkApi`, `clerkAccountDeletion`). */
export async function consumeGlobalRateLimit(ctx: MutationCtx, name: RateLimitName): Promise<void> {
  const { ok } = await rateLimiter.limit(ctx, name);
  if (!ok) fail("53300", `too many requests: ${name}`);
}

/**
 * A token bucket: `rate` tokens come back per `period` ms, up to `capacity` (default `rate`). With
 * `shards`, the bucket is split into that many rows, each with 1/shards of the rate and capacity.
 */
type TokenBucket = { kind: "token bucket"; rate: number; period: number; capacity?: number; shards?: number };
type RateLimitArgs = { key?: string; count?: number };
type RateLimitStatus = { ok: true; retryAfter?: number } | { ok: false; retryAfter: number };
type Probe = { ok: boolean; retryAfter?: number; value: number; ts: number; shard: number; existing: Doc<"rate_limits"> | null };
type Update = Omit<Probe, "ok" | "retryAfter">;

// With fewer shards, checking a second one would read nearly all of them anyway.
const MIN_CHOOSE_TWO = 3;

/** Takes `count` (default 1) tokens, or none when there are too few. `retryAfter` is the ms until there would be enough. */
async function limit(ctx: MutationCtx, name: RateLimitName, args: RateLimitArgs = {}): Promise<RateLimitStatus> {
  const { status, updates } = await take(ctx, name, args);
  for (const { existing, value, ts, shard } of updates) {
    if (existing) await ctx.db.patch(existing._id, { value, ts });
    else await ctx.db.insert("rate_limits", { name, key: args.key, shard, value, ts });
  }
  return status;
}

/** What `limit` would answer, without taking anything. */
async function check(ctx: QueryCtx, name: RateLimitName, args: RateLimitArgs = {}): Promise<RateLimitStatus> {
  return (await take(ctx, name, args)).status;
}

export const tokenBuckets = { limit, check };

/**
 * A sharded bucket reads one random shard, and a second ("power of two choices") once the first has
 * a row: it takes from the fuller one that has enough, or from both together when neither has.
 */
async function take(ctx: QueryCtx, name: RateLimitName, args: RateLimitArgs): Promise<{ status: RateLimitStatus; updates: Update[] }> {
  const bucket: TokenBucket = LIMITS[name];
  const shards = Math.round(bucket.shards || 1);
  const capacity = bucket.capacity ?? bucket.rate;
  const count = args.count ?? 1;
  const max = capacity / (shards < MIN_CHOOSE_TWO ? 1 : shards / 2);
  if (count > max) throw new Error(`Rate limit ${name} count ${count} exceeds ${max}` + (shards > 1 ? ` per ${shards} shards.` : "."));
  const shardRate = bucket.rate / shards;
  const shardCapacity = capacity / shards;
  const now = Date.now();
  const refill = (existing: Doc<"rate_limits"> | null, count: number) => {
    const state = existing ?? { value: shardCapacity, ts: now };
    const perMs = shardRate / bucket.period;
    const value = Math.min(state.value + (now - state.ts) * perMs, shardCapacity) - count;
    return { ok: value >= 0, retryAfter: value < 0 ? -value / perMs : undefined, value, ts: now };
  };
  const probe = async (shard: number): Promise<Probe> => {
    const existing = await ctx.db
      .query("rate_limits")
      .withIndex("by_name_key_shard", (q) => q.eq("name", name).eq("key", args.key).eq("shard", shard))
      .unique();
    return { ...refill(existing, count), shard, existing };
  };
  const single = ({ ok, retryAfter, ...update }: Probe) => ({
    status: (ok ? { ok, retryAfter } : { ok, retryAfter: retryAfter! }) as RateLimitStatus,
    updates: ok ? [update] : [],
  });

  const first = Math.floor(Math.random() * shards);
  const second = (first + 1 + Math.floor(Math.random() * (shards - 1))) % shards;
  const one = await probe(first);
  if (!one.existing || shards < MIN_CHOOSE_TWO) return single(one);
  const two = await probe(second);
  if (one.ok && two.ok) return single(one.value > two.value ? one : two);
  if (one.ok || two.ok) return single(one.ok ? one : two);

  // Neither shard has enough on its own: take from both so they end up level.
  const half = (one.value + two.value + count) / 2;
  const shared = [one, two].map(({ value, shard, existing }) => ({ ...refill(existing, value + count - half), shard, existing }));
  const [a, b] = shared.map((probe) => probe.retryAfter);
  if (!shared[0].ok && !shared[1].ok) return { status: { ok: false, retryAfter: Math.max(a!, b!) }, updates: [] };
  const ok = shared[0].ok && shared[1].ok;
  const updates = ok ? shared.map(({ value, ts, shard, existing }) => ({ value, ts, shard, existing })) : [];
  if (!a && !b) return { status: { ok: true }, updates };
  return { status: { ok, retryAfter: Math.max(a ?? 0, b ?? 0) } as RateLimitStatus, updates };
}
