import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, listActiveMembers } from "./access";
import { hasActiveCall } from "./calls";
import type { ReaderCtx, WriterCtx } from "./db";
import { fail } from "./errors";
import { enqueueNotificationForUser } from "./notifications";
import { refreshGameActivityTurns } from "./liveActivities";
import { isGamePresent } from "./presence";
import { addMs, nowIso } from "./time";
import type { GAME_KINDS } from "./validators";

// Helpers every game shares: settings, presence, invites, and pushes. Draw & Guess has its own
// in drawAndGuess.ts. This file must not import the registry (gameRegistry.ts) or any game.

export type GameKind = (typeof GAME_KINDS)[number];
export type GameSettings = Doc<"game_settings">;

/** The game screen counts as closed this long after its last heartbeat. The app sends one every 30 seconds. */
export const GAME_PRESENCE_TIMEOUT_MS = 60_000;
export const INVITE_INTERVAL_MS = 15 * 60_000;
/** An open game screen moves the game's last played time forward at most this often. Closing the screen always does. */
export const PLAYED_AT_INTERVAL_MS = 5 * 60_000;
export const TURN_REMINDER_AFTER_MS = 72 * 3_600_000;

/**
 * Runs `remind` on each due turn and returns the pushes it queued. `remind` marks its turn as
 * reminded before anything else, so a turn that throws keeps that mark and goes to the log, and the
 * next run skips it until a new turn clears the mark. Without this, one broken turn would stay first
 * in its game's index and hold back that game's reminders for every couple.
 */
export async function remindEachTurn<Turn extends { id: string }>(
  kind: string,
  turns: Turn[],
  remind: (turn: Turn) => Promise<number>,
): Promise<number> {
  let sent = 0;
  for (const turn of turns) {
    try {
      sent += await remind(turn);
    } catch (error) {
      console.error("game turn reminder failed", { kind, turn_id: turn.id, error: String(error) });
    }
  }
  return sent;
}

/**
 * Names the current copy of the game data, from `PAEONIA_DATA_EPOCH`. Every game state read returns it.
 * A phone keeps its own newer copy of a game over an older answer, so after a backup restore or a hand
 * edit that removes or rolls back game rows, set a new value. A phone that sees another value takes the
 * server's games as they are.
 */
export function dataEpoch(): string {
  return process.env.PAEONIA_DATA_EPOCH ?? "";
}

// --- Lookups ----------------------------------------------------------------

export async function getGameSettings(ctx: ReaderCtx, coupleId: string): Promise<GameSettings | null> {
  return await ctx.db
    .query("game_settings")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .unique();
}

export async function requireGameSettings(ctx: ReaderCtx, coupleId: string): Promise<GameSettings> {
  const settings = await getGameSettings(ctx, coupleId);
  if (!settings) return fail("23514", "game settings are required");
  return settings;
}

/** Fails with 42501 unless `userId` is an active, entitled member of the couple. */
export async function requireCoupleAccess(ctx: ReaderCtx, userId: string, coupleId: string): Promise<void> {
  if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
    fail("42501", "active entitled couple access is required");
  }
}

/** The active partner of `userId`. Fails with 23514 when there is none. */
export async function requirePartnerId(ctx: ReaderCtx, coupleId: string, userId: string): Promise<string> {
  const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
  if (!partner) return fail("23514", "a game needs two active partners");
  return partner.user_id;
}

// --- History pages ----------------------------------------------------------

/** The most finished games or rounds one history page returns. */
const MAX_HISTORY_PAGE = 50;

/** The checked page size and cursor of a history read. Without a cursor the page starts at the newest. */
export function historyPage(
  limit: number,
  cursor: number | null | undefined,
  cursorName: "game number" | "round number" | "figure number",
): { limit: number; before: number } {
  if (!Number.isFinite(limit) || limit < 1) fail("23514", "limit must be 1 or more");
  const before = cursor ?? Number.MAX_SAFE_INTEGER;
  if (Number.isNaN(before)) fail("23514", `${cursorName} cursor must be a number`);
  return { limit: Math.min(Math.floor(limit), MAX_HISTORY_PAGE), before };
}

// --- Invites ----------------------------------------------------------------

/**
 * One thing a game waits on a person for, such as their turn or a result they have not seen. `key`
 * names this wait and changes when the wait does, so a wait the person put aside with "Not now"
 * (`game_hidden_waits`) comes back on its own when the partner moves or a new result or invite arrives.
 */
export type GameWait = {
  kind: GameKind;
  key: string;
  /** When the wait ends by itself: an invite's does. Missing for a wait that lasts until someone acts. */
  until?: string;
};

/**
 * The partner's invites that still wait for `userId`: sent within `INVITE_INTERVAL_MS`, the time its
 * sender waits before another one, and not answered. Opening the game answers an invite.
 */
export async function openGameInvitesFor(ctx: ReaderCtx, coupleId: string, userId: string): Promise<GameWait[]> {
  const since = addMs(nowIso(), -INVITE_INTERVAL_MS);
  const invites = await ctx.db
    .query("game_invites")
    .withIndex("by_couple_id_kind_sender_user_id", (q) => q.eq("couple_id", coupleId))
    .collect();
  return invites
    .filter((invite) => invite.sender_user_id !== userId && invite.answered_at === undefined && invite.sent_at > since)
    .map((invite) => ({
      kind: invite.kind,
      key: `invite:${invite._id}:${invite.sent_at}`,
      until: addMs(invite.sent_at, INVITE_INTERVAL_MS),
    }));
}

/** `userId` opened the game, which answers the partner's invite to it. Writes once per invite. */
export async function answerGameInvite(ctx: WriterCtx, coupleId: string, kind: GameKind, userId: string): Promise<void> {
  const invites = await ctx.db
    .query("game_invites")
    .withIndex("by_couple_id_kind_sender_user_id", (q) => q.eq("couple_id", coupleId).eq("kind", kind))
    .collect();
  for (const invite of invites) {
    if (invite.sender_user_id !== userId && invite.answered_at === undefined) await ctx.db.patch(invite._id, { answered_at: nowIso() });
  }
}

// --- Notifications ----------------------------------------------------------

/**
 * `game_turn_ready`: the partner's move is done and it is your turn. `game_result`: the partner
 * finished something you were waiting to see. `game_invite`: "want to play?". `game_turn_reminder`:
 * your turn waited `TURN_REMINDER_AFTER_MS`.
 */
export type GamePushKind = "game_turn_ready" | "game_result" | "game_invite" | "game_turn_reminder";

/** The link a game push opens: `paeonia://games/draw-and-guess`, `paeonia://games/mind-meld`, and so on. */
export function gameDeepLink(kind: GameKind): string {
  return `paeonia://games/${kind.replaceAll("_", "-")}`;
}

/**
 * Queues one lock-screen-safe push. The payload names the game and the people, never the
 * move, a word, or a drawing. `skipIfPresent` drops the push when the recipient has the game open.
 * A turn or a result also has the couple's game Live Activities read the turn again, open game or not,
 * and waits at the send while the recipient's activity says "Your turn" for that game.
 * Returns the number of rows queued.
 */
export async function enqueueGamePush(
  ctx: WriterCtx,
  args: {
    kind: GamePushKind;
    game_kind: GameKind;
    couple_id: string;
    game_id?: string;
    round_id?: string;
    actor_user_id: string;
    recipient_user_id: string;
    dedupe_key: string;
    skipIfPresent?: boolean;
    /** A fixed token the game picks, such as `last_line`, never content. It picks the copy in `GamePushCopy.steps`. */
    step?: string;
    /** Sends the push this long from now instead of at once, except during an active call. The drain checks it again when it is due. */
    delay_ms?: number;
  },
): Promise<number> {
  if (args.kind === "game_turn_ready" || args.kind === "game_result") {
    await refreshGameActivityTurns(ctx, args.couple_id, args.game_kind, args.recipient_user_id);
  }
  if (args.skipIfPresent && (await isGamePresent(ctx, args.couple_id, args.game_kind, args.recipient_user_id))) {
    return 0;
  }
  const delayMs = args.delay_ms && !(await hasActiveCall(ctx, args.couple_id)) ? args.delay_ms : 0;
  return await enqueueNotificationForUser(ctx, {
    recipient_user_id: args.recipient_user_id,
    kind: args.kind,
    payload: {
      type: args.kind,
      ...(args.kind === "game_invite" ? { invite_sent_at: nowIso() } : {}),
      game_kind: args.game_kind,
      couple_id: args.couple_id,
      ...(args.game_id ? { game_id: args.game_id } : {}),
      ...(args.round_id ? { round_id: args.round_id } : {}),
      ...(args.step ? { step: args.step } : {}),
      actor_user_id: args.actor_user_id,
      route: "games",
      deeplink: gameDeepLink(args.game_kind),
    },
    dedupe_key: args.dedupe_key,
    apns_push_type: "alert",
    apns_collapse_id: `game:${args.game_kind}:${args.couple_id}`,
    scheduled_for: delayMs > 0 ? addMs(nowIso(), delayMs) : nowIso(),
  });
}

// --- Reads ------------------------------------------------------------------

export function settingsJson(settings: GameSettings) {
  return {
    couple_id: settings.couple_id,
    play_style: settings.play_style,
    language: settings.language,
    updated_by_user_id: settings.updated_by_user_id,
    seen_by_user_ids: settings.seen_by_user_ids,
    created_at: settings.created_at,
    updated_at: settings.updated_at,
  };
}
