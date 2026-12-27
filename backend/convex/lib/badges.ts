import type { Doc } from "../_generated/dataModel";
import { findEntitledCouple } from "./access";
import { findCoupleDayAt } from "./coupleDays";
import { instancesOfDay, isLive, visibleAnswersOf } from "./dailyQuestions";
import type { ReaderCtx, WriterCtx } from "./db";
import { gamesWaitingFor } from "./gameRegistry";
import { MAX_WAITING_LETTERS } from "./letters";
import { chatWithWaitingAsk } from "./locationAsk";
import { insertNotificationOutbox, listActiveUserDevices, preferenceAllows } from "./notifications";
import { addMs, nowIso } from "./time";
import { topicWaitsForUser } from "./topics";
import { pushStatus } from "./pushStatus";

// The app icon counts outstanding conversations, games, unseen partner stories, unopened letters and
// replies to problem reports the person has not read. A question with both an unopened answer and
// unread messages counts once. Reminders, streaks and the trial notice never count. Notification
// preferences filter the icon, except for replies, which have no switch.
// The server sends the number as `aps.badge`: in every alert, and in a badge-only push
// (`queueBadgeUpdate`) when something was read on another phone.
//
// The app's tab badges show the same counts split by tab, so the icon never shows a number that no
// tab explains. The tabs ignore the Notifications switches, since those turn off pushes and not
// what the app shows.
//
// A query reruns when a row it read changes, never when time passes. Four counts also change with
// the clock: access ends, the couple day ends, a story leaves the Us tab after a day, and an invite
// stops waiting after 15 minutes. `changes_at` says when the first of these can happen, so the app
// asks again then and not before.

/** How long a story stays on the Us tab, so how long an unseen one counts. */
const STORY_BADGE_MS = 24 * 60 * 60 * 1000;
/** A badge-only push waits this long, so a burst of reads sends one number. */
const BADGE_UPDATE_DELAY_MS = 30 * 1000;
/** How far back a pending badge-only push can be. More than its delay plus send retries. */
const BADGE_UPDATE_LOOKBACK_MS = 10 * 60 * 1000;

/** What waits for one person, by the tab that shows it, and the number on the app icon. */
export type BadgeCounts = {
  /** Distinct chats and question conversations with an unread message or an outstanding answer. */
  questions: number;
  /** Games that wait on this person, and open invites, that came after they last saw the Games tab. */
  games: number;
  /** The partner's stories still on the Us tab that this person has not opened, and their delivered unopened letters. */
  us: number;
  /** Replies to this person's problem reports that they have not read, shown on the You tab. */
  more: number;
  /** The tabs' items of the kinds whose alerts are on in Notifications. */
  icon: number;
  /** The first time the clock alone can change these counts, or null when only a write can. */
  changes_at: string | null;
};

const NO_BADGES: BadgeCounts = { questions: 0, games: 0, us: 0, more: 0, icon: 0, changes_at: null };

type BadgeRecipient = {
  preference: Doc<"notification_preferences"> | null;
  topicWaits: ReturnType<typeof topicWaitsForUser>;
};

/** What waits for `userId`. All zero without an entitled couple. */
export async function badgeCountsForUser(
  ctx: ReaderCtx,
  userId: string,
  now: string = nowIso(),
  recipient?: BadgeRecipient,
): Promise<BadgeCounts> {
  const couple = await findEntitledCouple(ctx, userId);
  if (couple === null) return NO_BADGES;
  const { coupleId } = couple;
  const [
    chats,
    { waiting: answers, endsAt: answersEndAt },
    topicWaiting,
    storyEnds,
    letters,
    gameWaits,
    replies,
    preference,
  ] = await Promise.all([
    unreadChats(ctx, coupleId, userId),
    answersWaiting(ctx, coupleId, userId, now),
    (recipient?.topicWaits ?? topicWaitsForUser(ctx, userId))(coupleId),
    unseenStoryEnds(ctx, coupleId, userId, now),
    unopenedLetters(ctx, coupleId, userId),
    gamesWaitingFor(ctx, coupleId, userId),
    unreadProblemReportReplies(ctx, userId),
    recipient ? recipient.preference : ctx.db
      .query("notification_preferences")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId))
      .unique(),
  ]);
  for (const questionId of topicWaiting) {
    answers.add(`question:${questionId}`);
  }
  const stories = storyEnds.length;
  const games = gameWaits.length;
  // Every counted kind has a switch, and a missing preference row blocks those kinds.
  const allows = (kind: Parameters<typeof preferenceAllows>[0]) =>
    preference !== null && preferenceAllows(kind, "alert", preference);
  // An unseen answer and an unread message can point to the same question card.
  const iconConversations = new Set([
    ...(allows("thread_message_sent") ? chats : []),
    ...(allows("partner_answered") ? answers : []),
  ]);
  const icon = iconConversations.size +
    (allows("story_posted") ? stories : 0) +
    (allows("letter_arrived") ? letters : 0) +
    (allows("game_turn_ready") ? games : 0) +
    replies;
  return {
    // The Questions tab lists every chat: a question's, a memory's and a story's.
    questions: new Set([...chats, ...answers]).size,
    games,
    us: stories + letters,
    more: replies,
    icon,
    changes_at: earliest([couple.accessUntil, answersEndAt, ...storyEnds, ...gameWaits.map((wait) => wait.until)]),
  };
}

function earliest(times: (string | null | undefined)[]): string | null {
  return times.filter((time) => typeof time === "string").sort()[0] ?? null;
}

/** The number on the app icon for `userId`. Zero without an entitled couple. */
export async function badgeCountForUser(
  ctx: ReaderCtx, userId: string, now: string = nowIso(), recipient?: BadgeRecipient,
): Promise<number> {
  return (await badgeCountsForUser(ctx, userId, now, recipient)).icon;
}

/** The most chats the icon counts. Past it the number on the icon stops growing. */
const MAX_UNREAD_CHATS = 99;

/**
 * Chats that wait for this person (`unread_for_user_id`, kept by `refreshThreadSummary`), whatever
 * they are about, and the couple chat while an ask for location waits there. A chat that cannot be
 * opened waits for nobody, so every row read here counts.
 */
async function unreadChats(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Set<string>> {
  const threads = await ctx.db
    .query("conversation_threads")
    .withIndex("by_couple_id_unread_for_user_id", (q) => q.eq("couple_id", coupleId).eq("unread_for_user_id", userId))
    .take(MAX_UNREAD_CHATS);
  const waiting = new Set<string>();
  const asked = await chatWithWaitingAsk(ctx, coupleId, userId);
  if (asked) waiting.add(`thread:${asked}`);
  const dailyThreads: Doc<"conversation_threads">[] = [];
  for (const thread of threads) {
    if (thread.kind === "daily_question") {
      dailyThreads.push(thread);
    } else {
      waiting.add(`thread:${thread.id}`);
    }
  }
  if (dailyThreads.length > 0) {
    const links = await Promise.all(
      dailyThreads.map((thread) =>
        ctx.db
          .query("daily_question_threads")
          .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
          .unique(),
      ),
    );
    for (const daily of links) {
      if (daily) waiting.add(`question:${daily.question_id}`);
    }
  }
  return waiting;
}

/**
 * Today's questions the partner answered and this person has not opened since: one to answer to
 * see theirs, or one whose reveal is ready. Only the couple day running now, so an old question
 * never keeps the badge up. `endsAt` is when that day ends, while anything waits.
 */
async function answersWaiting(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
  now: string,
): Promise<{ waiting: Set<string>; endsAt: string | null }> {
  const waiting = new Set<string>();
  const day = await findCoupleDayAt(ctx, coupleId, now);
  if (!day) return { waiting, endsAt: null };
  for (const instance of await instancesOfDay(ctx, day.id)) {
    if (!isLive(instance)) continue;
    const answers = await visibleAnswersOf(ctx, instance.id);
    if (!answers.some((answer) => answer.user_id !== userId)) continue;
    const seen = await ctx.db
      .query("daily_answer_seen_states")
      .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id).eq("user_id", userId))
      .unique();
    if (!seen) waiting.add(`question:${instance.question_id}`);
  }
  return { waiting, endsAt: waiting.size > 0 ? day.ends_at : null };
}

/** When each of the partner's stories still on the Us tab that this person has not opened leaves it. */
async function unseenStoryEnds(ctx: ReaderCtx, coupleId: string, userId: string, now: string): Promise<string[]> {
  const stories = await ctx.db
    .query("stories")
    .withIndex("by_couple_id_seen_at_deleted_at_created_at", (q) =>
      q.eq("couple_id", coupleId).eq("seen_at", undefined).eq("deleted_at", undefined).gt("created_at", addMs(now, -STORY_BADGE_MS)),
    )
    .collect();
  return stories
    .filter((story) => story.author_user_id !== userId)
    .map((story) => addMs(story.created_at, STORY_BADGE_MS));
}

/** Letters delivered to this person that they have not opened, up to `MAX_WAITING_LETTERS`. */
async function unopenedLetters(ctx: ReaderCtx, coupleId: string, userId: string): Promise<number> {
  const letters = await ctx.db
    .query("letters")
    .withIndex("by_couple_id_recipient_user_id_deleted_at_state_delivered_at", (q) =>
      q.eq("couple_id", coupleId).eq("recipient_user_id", userId).eq("deleted_at", undefined).eq("state", "delivered"))
    .take(MAX_WAITING_LETTERS);
  return letters.filter((letter) => letter.moderation_status === "visible").length;
}

/** The most unread replies the icon counts. A person has a handful of reports at most. */
const MAX_UNREAD_REPLIES = 99;

/** Replies to this person's problem reports that they have not read since (`problemReports.ts`). */
async function unreadProblemReportReplies(ctx: ReaderCtx, userId: string): Promise<number> {
  const reports = await ctx.db
    .query("problem_reports")
    .withIndex("by_user_id_reply_seen", (q) => q.eq("user_id", userId).eq("reply_seen", false))
    .take(MAX_UNREAD_REPLIES);
  return reports.length;
}

/**
 * Queues a badge-only push to each of the person's phones, so a read on one phone lowers the badge
 * on the others. It goes out `BADGE_UPDATE_DELAY_MS` from now and reads the count when it is sent.
 * A phone that already has one waiting gets no second one. Never throws.
 */
export async function queueBadgeUpdate(ctx: WriterCtx, userId: string): Promise<number> {
  try {
    const now = nowIso();
    const recent = await ctx.db
      .query("notification_outbox")
      .withIndex("by_recipient_user_id_kind_created_at", (q) =>
        q.eq("recipient_user_id", userId).eq("kind", "badge_update").gte("created_at", addMs(now, -BADGE_UPDATE_LOOKBACK_MS)),
      )
      .collect();
    const waiting = new Set(
      recent.filter(isPending).map((row) => row.target_device_id),
    );
    const scheduledFor = addMs(now, BADGE_UPDATE_DELAY_MS);
    let queued = 0;
    for (const device of await listActiveUserDevices(ctx, userId)) {
      if (waiting.has(device.id)) continue;
      const inserted = await insertNotificationOutbox(ctx, {
        recipient_user_id: userId,
        target_device_id: device.id,
        push_token_hash: device.push_token_hash,
        apns_environment: device.apns_environment,
        kind: "badge_update",
        payload: { type: "badge_update" },
        dedupe_key: `badge_update:${device.id}:${scheduledFor}`,
        apns_push_type: "alert",
        apns_collapse_id: "badge",
        scheduled_for: scheduledFor,
      });
      if (inserted) queued += 1;
    }
    return queued;
  } catch {
    // A badge must never make the write that changed it fail.
    return 0;
  }
}

function isPending(row: Doc<"notification_outbox">): boolean {
  return pushStatus(row) === "pending";
}
