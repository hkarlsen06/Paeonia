import { HOUR, MINUTE, RateLimiter } from "@convex-dev/rate-limiter";
import { components } from "../_generated/api";
import type { MutationCtx } from "../_generated/server";
import { fail } from "./errors";

/**
 * Every rate limit, keyed by the Paeonia user id. Content limits sit far above
 * what a couple does, and their capacity lets a phone that was offline for days
 * send its whole backlog at once (a chat message holds up to 4 photos, a memory
 * up to 5 per partner).
 */
const LIMITS = {
  // 30 invite code tries per user in ten minutes, and 10 failed tries of one code.
  // `pairing.ts` consumes them in `recordAttempt`.
  pairingInviteAttempt: { kind: "token bucket", rate: 30, period: 10 * MINUTE },
  pairingInviteCodeFailure: { kind: "token bucket", rate: 10, period: 10 * MINUTE },
  // Codes that could not be joined, per user and day. A code has 32^6 values, so the misses an
  // account may make bound how many couples a guesser can reach. Nobody mistypes a code 20 times a day.
  pairingInviteMiss: { kind: "token bucket", rate: 20, period: 24 * HOUR, capacity: 20 },
  pairingInviteCreate: { kind: "token bucket", rate: 30, period: HOUR },
  threadMessage: { kind: "token bucket", rate: 600, period: HOUR, capacity: 300 },
  memoryCreate: { kind: "token bucket", rate: 100, period: HOUR, capacity: 100 },
  storyPost: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  noteSet: { kind: "token bucket", rate: 60, period: HOUR, capacity: 60 },
  letterSend: { kind: "token bucket", rate: 30, period: HOUR, capacity: 30 },
  letterEdit: { kind: "token bucket", rate: 60, period: HOUR, capacity: 60 },
  mediaUpload: { kind: "token bucket", rate: 300, period: HOUR, capacity: 300 },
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
  // often that key may ask. The app calls it after a link or unlink and on launch until it worked.
  // Keyed by the Clerk user id.
  signInMethodsSync: { kind: "token bucket", rate: 60, period: HOUR, capacity: 20 },
  // `verify_purchase` and `redeem_streak_restore` ask Apple's App Store Server API with the app's key
  // on every call. The app verifies a purchase when it happens and the current ones when it syncs,
  // a few per launch.
  purchaseVerify: { kind: "token bucket", rate: 60, period: HOUR, capacity: 20 },
  // Starting a call. A retry of the same call and answering a ringing call count too.
  startCall: { kind: "token bucket", rate: 60, period: HOUR, capacity: 20 },
} as const;

export const rateLimiter = new RateLimiter(components.rateLimiter, LIMITS);

export type RateLimitName = keyof typeof LIMITS;

/**
 * Takes one from the user's `name` bucket, or fails with
 * `53300 too many requests: <name>` when it is empty. Call it inside the
 * `runClientOperation` callback, so a replay of a stored write costs nothing and
 * a refused write rolls back with the mutation. The app keeps a write refused
 * with `53300` and sends it again later.
 */
export async function consumeRateLimit(ctx: MutationCtx, name: RateLimitName, userId: string): Promise<void> {
  const { ok } = await rateLimiter.limit(ctx, name, { key: userId });
  if (!ok) fail("53300", `too many requests: ${name}`);
}
