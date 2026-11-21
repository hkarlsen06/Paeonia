import { v } from "convex/values";
import { internalMutation, internalQuery } from "./_generated/server";
import { queueBadgeUpdate } from "./lib/badges";
import { internal } from "./_generated/api";
import { chainIsRunning, recordChainPage, runCronItem } from "./lib/cronRuns";
import {
  gameLanguageChanged,
  gameTurn,
  hiddenGameKinds,
  hideGameWaits,
  markGameWaitsSeen,
  sendDueTurnRemindersOf,
  turnReminderKinds,
} from "./lib/gameRegistry";
import { nowIso } from "./lib/time";
import { gameKind, gameLanguage } from "./lib/validators";

// The jobs that need every game's backend (lib/gameRegistry.ts). They live in their own module
// so games.ts, whose queries run on every app launch, does not load all game code on each call.
// Convex evaluates a function's whole import graph on every call, and there is no lazy import.

/** The couple changed the game language. Redoes content that every game already offered. `games.set_game_settings` calls it. */
export const language_changed = internalMutation({
  args: { couple_id: v.string(), language: gameLanguage },
  handler: async (ctx, args): Promise<null> => {
    await gameLanguageChanged(ctx, args.couple_id, args.language);
    return null;
  },
});

/**
 * The single reminder for each turn that waited 72 hours, for every game with turns. Each game
 * runs in its own transaction, so one that fails leaves the others alone. While a game has more
 * due turns than one run takes, the job runs again a second later, and a cron start skips while
 * that chain runs. Returns the pushes this run queued.
 */
export const send_due_game_turn_reminders = internalMutation({
  args: { p_chained: v.optional(v.boolean()) },
  handler: async (ctx, args): Promise<number> => {
    if (!args.p_chained && (await chainIsRunning(ctx, "game_turn_reminders"))) return 0;
    const now = nowIso();
    let sent = 0;
    let more = false;
    for (const kind of turnReminderKinds()) {
      const result = await runCronItem("game_turn_reminders", kind, () =>
        ctx.runMutation(internal.gameHooks.send_game_turn_reminders_of_kind, { kind, now }),
      );
      sent += result?.sent ?? 0;
      more ||= result?.more ?? false;
    }
    if (more) {
      const next = await ctx.scheduler.runAfter(1000, internal.gameHooks.send_due_game_turn_reminders, { p_chained: true });
      await recordChainPage(ctx, "game_turn_reminders", next);
    }
    return sent;
  },
});

/** The due turn reminders of one game, in their own transaction. */
export const send_game_turn_reminders_of_kind = internalMutation({
  args: { kind: gameKind, now: v.string() },
  handler: async (ctx, args): Promise<{ sent: number; more: boolean }> => await sendDueTurnRemindersOf(ctx, args.kind, args.now),
});

/**
 * The kinds the user put aside with "Not now", for `games.get_games_overview`. Reads every game's
 * waits, so the overview re-runs when one changes. The caller checks couple access.
 */
export const hidden_game_kinds = internalQuery({
  args: { couple_id: v.string(), user_id: v.string() },
  handler: async (ctx, args) => await hiddenGameKinds(ctx, args.couple_id, args.user_id),
});

/** Whose turn it is in `kind` for the viewer of a game Live Activity (lib/liveActivities.ts). The caller checks couple access. */
export const game_turn = internalQuery({
  args: { couple_id: v.string(), viewer_user_id: v.string(), partner_user_id: v.string(), kind: gameKind },
  handler: async (ctx, args) => await gameTurn(ctx, args.couple_id, args.viewer_user_id, args.partner_user_id, args.kind),
});

/**
 * "Not now" on a game, run by `games.hide_waiting_game` after its access check. Updates the icon badge
 * on the user's other phones when it hid something new.
 */
export const hide_waiting_game = internalMutation({
  args: { couple_id: v.string(), user_id: v.string(), kind: gameKind },
  handler: async (ctx, args): Promise<null> => {
    if (await hideGameWaits(ctx, args.couple_id, args.user_id, args.kind)) await queueBadgeUpdate(ctx, args.user_id);
    return null;
  },
});

/** The Games tab showed, run by `games.mark_waiting_games_seen` after its access check. Updates the icon badge on the user's other phones. */
export const mark_waiting_games_seen = internalMutation({
  args: { couple_id: v.string(), user_id: v.string() },
  handler: async (ctx, args): Promise<null> => {
    if (await markGameWaitsSeen(ctx, args.couple_id, args.user_id)) await queueBadgeUpdate(ctx, args.user_id);
    return null;
  },
});
