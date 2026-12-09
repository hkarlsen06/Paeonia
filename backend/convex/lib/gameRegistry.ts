import { canAccessCoupleContent } from "./access";
import { boardGameBackend } from "./boardGameBackend";
import { piccanteBackend } from "./piccante";
import { consensioBackend } from "./consensio";
import type { CoupleRows, ReaderCtx, WriterCtx } from "./db";
import { drawAndGuessBackend } from "./drawAndGuess";
import { exquisiteCorpseBackend } from "./exquisiteCorpse";
import { guessMySpotBackend } from "./guessMySpot";
import { mindMeldBackend } from "./mindMeld";
import { storyChainBackend } from "./storyChain";
import type { GameLanguage } from "./gameWords";
import { INVITE_INTERVAL_MS, openGameInvitesFor, type GameKind, type GamePushKind, type GameWait } from "./games";
import type { GameTurn } from "./liveActivities";
import { isGamePresent } from "./presence";
import { addMs, nowIso } from "./time";
import { GAME_KINDS } from "./validators";

// The one place a game registers its backend hooks. The shared games code (games.ts, pushQueue.ts,
// relationship cleanup) calls the dispatchers below and never names a game. A new game adds its
// entry to GAME_BACKENDS. The push copy has its own table in notificationCopy.ts.

/** What the shared games code needs from one game. Each built game adds its entry to GAME_BACKENDS. */
export type GameBackend = {
  /** Whether a queued push of this game still has a reason to go out. Couple access is already checked, and invites never reach this. */
  pushStillWanted(
    ctx: ReaderCtx,
    push: GamePushKind,
    payload: Record<string, unknown>,
    recipientUserId: string,
  ): Promise<boolean>;
  /**
   * The couple's rows in each of this game's own tables, which the couple cleanup deletes a page at
   * a time. Shared rows (settings, presence, invites, play times, hidden and seen waits) are deleted for it.
   */
  coupleRows: CoupleRows[];
  /**
   * Sends the single reminder for each turn that waited TURN_REMINDER_AFTER_MS, for at most `limit`
   * turns, oldest first. Returns the pushes queued and the turns it looked at. Leave out for a game without turns.
   */
  sendDueTurnReminders?(ctx: WriterCtx, now: string, limit: number): Promise<{ sent: number; checked: number }>;
  /** The couple changed the game language. Redo content already offered in the old language. */
  onLanguageChanged?(ctx: WriterCtx, coupleId: string, language: GameLanguage): Promise<void>;
  /**
   * The couple's games of this backend that wait for `userId`, one wait per game: it is their turn,
   * or they have not seen the newest result. A game gives one wait even when both are true, with the
   * turn's key, and none for what waits for the partner. A key must change with every new turn and
   * every newer result, because a wait hidden with "Not now" comes back when its key changes. Leave
   * out for a game that only plays while both are online.
   */
  waitingFor?(ctx: ReaderCtx, coupleId: string, userId: string): Promise<GameWait[]>;
};

/** A kind without an entry has no backend yet. */
export const GAME_BACKENDS: Record<GameKind, GameBackend | null> = {
  draw_and_guess: drawAndGuessBackend,
  mind_meld: mindMeldBackend,
  exquisite_corpse: exquisiteCorpseBackend,
  story_chain: storyChainBackend,
  // The board games share one backend, which works on the couple's rows of every board game.
  connect_four: boardGameBackend,
  dots_and_boxes: boardGameBackend,
  ultimate_tic_tac_toe: boardGameBackend,
  piccante: piccanteBackend,
  ludo: boardGameBackend,
  consensio: consensioBackend,
  guess_my_spot: guessMySpotBackend,
};

const registered = (): GameBackend[] => GAME_KINDS.flatMap((kind) => GAME_BACKENDS[kind] ?? []);

/**
 * Whether a queued game push still has a reason to go out to `recipientUserId`, checked when the
 * push drain claims it. The recipient must still have couple access. An invite must still be open
 * and match the queued invitation.
 * Any other push belongs to the game named in `payload.game_kind`, which decides. A kind without an
 * entry in `GAME_BACKENDS` has nothing to wait for, so its pushes are out of date.
 */
export async function gamePushStillWanted(
  ctx: ReaderCtx,
  push: GamePushKind,
  payload: Record<string, unknown>,
  recipientUserId: string,
  now = nowIso(),
): Promise<{ wanted: true } | { wanted: false; reason: "ineligible" | "out_of_date" }> {
  const coupleId = typeof payload.couple_id === "string" ? payload.couple_id : null;
  if (!coupleId || !(await canAccessCoupleContent(ctx, recipientUserId, coupleId))) return { wanted: false, reason: "ineligible" };
  if (push === "game_invite") {
    const kind = GAME_KINDS.find(item => item === payload.game_kind);
    const sender = typeof payload.actor_user_id === "string" ? payload.actor_user_id : null;
    const invite = kind && sender ? await ctx.db.query("game_invites")
      .withIndex("by_couple_id_kind_sender_user_id", q =>
        q.eq("couple_id", coupleId).eq("kind", kind).eq("sender_user_id", sender)).unique() : null;
    return invite && invite.sender_user_id !== recipientUserId && invite.answered_at === undefined &&
      invite.sent_at > addMs(now, -INVITE_INTERVAL_MS) && invite.sent_at === payload.invite_sent_at
      ? { wanted: true } : { wanted: false, reason: "out_of_date" };
  }
  const kind = GAME_KINDS.find((item) => item === payload.game_kind);
  if (kind && (push === "game_turn_ready" || push === "game_result") &&
      await isGamePresent(ctx, coupleId, kind, recipientUserId)) {
    return { wanted: false, reason: "out_of_date" };
  }
  const backend = kind ? GAME_BACKENDS[kind] : null;
  let wanted = backend ? await backend.pushStillWanted(ctx, push, payload, recipientUserId) : false;
  // The recipient said "Not now" to the turn the reminder is about.
  if (wanted && kind && push === "game_turn_reminder") wanted = !(await hiddenGameKinds(ctx, coupleId, recipientUserId)).includes(kind);
  return wanted ? { wanted: true } : { wanted: false, reason: "out_of_date" };
}

/**
 * Everything that waits for `userId` in the couple: each backend's `waitingFor`, plus the partner's
 * invites that are still open. The board games share one backend, which gives the waits of all of
 * them, so each backend runs once. The caller checks couple access.
 */
async function gameWaits(
  ctx: ReaderCtx, coupleId: string, userId: string, kinds: readonly GameKind[] = GAME_KINDS,
): Promise<GameWait[]> {
  const uniqueBackends = [...new Set(kinds.map((kind) => GAME_BACKENDS[kind]))].filter(
    (backend): backend is NonNullable<typeof backend> => backend !== null && backend !== undefined,
  );
  const [invites, ...backendWaits] = await Promise.all([
    openGameInvitesFor(ctx, coupleId, userId),
    ...uniqueBackends.map(async (backend) => (await backend.waitingFor?.(ctx, coupleId, userId)) ?? []),
  ]);
  const waits = [...invites, ...backendWaits.flat()];
  return waits.filter((wait) => kinds.includes(wait.kind));
}

/**
 * Whose turn it is in `kind`, from the viewer's side, for the game Live Activity: `yours` when
 * something in that game waits for the viewer, else `theirs` when something waits for the partner,
 * else `none`. Reads only the game's own waits, not invites. The caller checks couple access.
 */
export async function gameTurn(
  ctx: ReaderCtx, coupleId: string, viewerUserId: string, partnerUserId: string, kind: GameKind,
): Promise<GameTurn> {
  // The board games share one backend, so the waits are filtered to this kind.
  const waitsFor = async (userId: string) =>
    ((await GAME_BACKENDS[kind]?.waitingFor?.(ctx, coupleId, userId)) ?? []).some((wait) => wait.kind === kind);
  if (await waitsFor(viewerUserId)) return "yours";
  return (await waitsFor(partnerUserId)) ? "theirs" : "none";
}

/** The wait keys `userId` hid with "Not now", by kind. */
async function hiddenWaitKeys(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Map<GameKind, Set<string>>> {
  const rows = await ctx.db
    .query("game_hidden_waits")
    .withIndex("by_couple_id_user_id_kind", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .collect();
  return new Map(rows.map((row) => [row.kind, new Set(row.wait_keys)]));
}

/** One wait as `game_seen_waits` stores it. Keys are only unique within a kind. */
const seenKey = (wait: GameWait) => `${wait.kind}:${wait.key}`;

/** The waits `userId` has seen on the Games tab, as `seenKey`s. */
async function seenWaitKeys(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Set<string>> {
  const row = await ctx.db
    .query("game_seen_waits")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
  return new Set(row?.wait_keys ?? []);
}

/**
 * The waits for `userId` in the couple that the app icon badge and the Games tab badge count. A
 * wait the person hid with "Not now" or already saw on the Games tab does not count. The caller
 * checks couple access.
 */
export async function gamesWaitingFor(ctx: ReaderCtx, coupleId: string, userId: string): Promise<GameWait[]> {
  const hidden = await hiddenWaitKeys(ctx, coupleId, userId);
  const seen = await seenWaitKeys(ctx, coupleId, userId);
  return (await gameWaits(ctx, coupleId, userId))
    .filter((wait) => !hidden.get(wait.kind)?.has(wait.key) && !seen.has(seenKey(wait)));
}

/**
 * The Games tab showed: what waits for `userId` now stops counting toward the badges, and stays
 * under "Right now". Returns whether anything new was marked. Safe to repeat.
 */
export async function markGameWaitsSeen(ctx: WriterCtx, coupleId: string, userId: string): Promise<boolean> {
  const keys = (await gameWaits(ctx, coupleId, userId)).map(seenKey);
  const row = await ctx.db
    .query("game_seen_waits")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
  if (!row) {
    if (keys.length === 0) return false;
    await ctx.db.insert("game_seen_waits", { couple_id: coupleId, user_id: userId, wait_keys: keys, seen_at: nowIso() });
    return true;
  }
  // Only the waits there now are kept, so the row never grows.
  if (row.wait_keys.join("\n") === keys.join("\n")) return false;
  const marked = keys.some((key) => !row.wait_keys.includes(key));
  await ctx.db.patch(row._id, { wait_keys: keys, seen_at: nowIso() });
  return marked;
}

/**
 * The kinds `userId` put aside with "Not now": every wait of the kind was there when they hid it.
 * A new turn, result or invite has a new key, so the kind is no longer hidden. The caller checks
 * couple access.
 */
export async function hiddenGameKinds(ctx: ReaderCtx, coupleId: string, userId: string): Promise<GameKind[]> {
  const hidden = await hiddenWaitKeys(ctx, coupleId, userId);
  if (hidden.size === 0) return [];
  const waits = await gameWaits(ctx, coupleId, userId, [...hidden.keys()]);
  return GAME_KINDS.filter((kind) => {
    const keys = hidden.get(kind);
    return keys !== undefined && waits.every((wait) => wait.kind !== kind || keys.has(wait.key));
  });
}

/**
 * "Not now": keeps what waits for `userId` in `kind` today from counting or showing until it changes.
 * Safe to repeat. Returns whether it changed anything.
 */
export async function hideGameWaits(ctx: WriterCtx, coupleId: string, userId: string, kind: GameKind): Promise<boolean> {
  const keys = (await gameWaits(ctx, coupleId, userId)).filter((wait) => wait.kind === kind).map((wait) => wait.key);
  const row = await ctx.db
    .query("game_hidden_waits")
    .withIndex("by_couple_id_user_id_kind", (q) => q.eq("couple_id", coupleId).eq("user_id", userId).eq("kind", kind))
    .unique();
  if (!row) {
    await ctx.db.insert("game_hidden_waits", { couple_id: coupleId, user_id: userId, kind, wait_keys: keys, hidden_at: nowIso() });
    return true;
  }
  if (row.wait_keys.join("\n") === keys.join("\n")) return false;
  await ctx.db.patch(row._id, { wait_keys: keys, hidden_at: nowIso() });
  return true;
}

/** Tells every game that the couple changed the game language. */
export async function gameLanguageChanged(ctx: WriterCtx, coupleId: string, language: GameLanguage): Promise<void> {
  for (const backend of registered()) await backend.onLanguageChanged?.(ctx, coupleId, language);
}

/** Turns one game backend reminds per mutation. A reminder costs about ten reads and a push. */
const TURN_REMINDERS_PER_RUN = 25;

/** One kind for each game backend with turn reminders. The board games share a backend, which is named once. */
export function turnReminderKinds(): GameKind[] {
  const seen = new Set<GameBackend>();
  return GAME_KINDS.filter((kind) => {
    const backend = GAME_BACKENDS[kind];
    if (!backend?.sendDueTurnReminders || seen.has(backend)) return false;
    seen.add(backend);
    return true;
  });
}

/** Sends due turn reminders of the backend of `kind`. `more` says turns may still wait. */
export async function sendDueTurnRemindersOf(ctx: WriterCtx, kind: GameKind, now: string): Promise<{ sent: number; more: boolean }> {
  const result = (await GAME_BACKENDS[kind]?.sendDueTurnReminders?.(ctx, now, TURN_REMINDERS_PER_RUN)) ?? { sent: 0, checked: 0 };
  return { sent: result.sent, more: result.checked === TURN_REMINDERS_PER_RUN };
}

/**
 * Every table that holds a couple's game rows: the shared settings, invites, play times, play days,
 * hidden and seen waits, then each game's own tables. Presence went when the relationship ended
 * (`endRelationshipForPair`). Drawing media is queued for deletion by the couple media sweep in
 * `cleanupCoupleContent`.
 */
export function coupleGameRows(): CoupleRows[] {
  return [
    (ctx, coupleId) => ctx.db.query("game_settings").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_invites").withIndex("by_couple_id_kind_sender_user_id", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_plays").withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_play_days").withIndex("by_couple_id_day", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_hidden_waits").withIndex("by_couple_id_user_id_kind", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("game_seen_waits").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId)),
    // The board games share one backend, so each backend is listed once.
    ...[...new Set(registered())].flatMap((backend) => backend.coupleRows),
  ];
}
