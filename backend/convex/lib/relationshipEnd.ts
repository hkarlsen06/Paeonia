import type { Infer } from "convex/values";
import { internal } from "../_generated/api";
import type { WriterCtx } from "./db";
import { withUpdatedAt } from "./db";
import { fail } from "./errors";
import { retireEpoch } from "./encryptionTrust";
import { encryptionAccount } from "./encryption";
import { discardLegacyMediaTicket } from "./legacyMediaTickets";
import { deleteFirstDayDraft, findFirstDayDraft } from "./firstDay";
import { deleteCoupleCallReports, endLiveCallOfCouple } from "./calls";
import { deleteHeartsForCouple } from "./hearts";
import { deleteMemberStatusForCouple } from "./memberStatus";
import { endCoupleGameActivities } from "./liveActivities";
import { queueBadgeUpdate } from "./badges";
import { deleteCoupleRecaps } from "./recap";
import { enqueueLockScreenRefreshForUser } from "./notifications";
import { removePresenceRooms } from "./presence";
import { createRelationshipSyncEvent } from "./syncEvents";
import { addDaysToInstant, nowIso } from "./time";
import type { relationshipEndReason } from "./validators";
import { clearSharedProfileNames } from "./profileNames";

export type RelationshipEndReason = Infer<typeof relationshipEndReason>;

/**
 * The reason the other partner's records carry. Only the person who blocked or reported knows
 * that they did, so the other partner reads what an ordinary leave writes. A new reason needs an
 * entry here, or `tsc` fails.
 */
const REASON_FOR_PARTNER: Record<RelationshipEndReason, RelationshipEndReason> = {
  user_left: "user_left",
  blocked: "user_left",
  reported: "user_left",
  moderation_block: "user_left",
  account_banned: "account_banned",
  account_deletion: "account_deletion",
};

/**
 * Port of the `delete_latest_locations_on_relationship_end` trigger. Call when
 * a couple stops being active.
 */
export async function deleteLatestLocationsForCouple(ctx: WriterCtx, coupleId: string): Promise<void> {
  const rows = await ctx.db
    .query("latest_partner_locations")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId))
    .collect();
  for (const row of rows) {
    await ctx.db.delete(row._id);
  }
}

/** Deletes the couple's together days. They span TOGETHER_DAYS_KEPT days at most. Returns the rows deleted. */
export async function deleteCoupleTogetherDays(ctx: WriterCtx, coupleId: string): Promise<number> {
  const days = await ctx.db
    .query("together_days")
    .withIndex("by_couple_id_end_date", (q) => q.eq("couple_id", coupleId))
    .collect();
  for (const row of days) await ctx.db.delete(row._id);
  return days.length;
}

/** Clears both members' nicknames for each other. Returns the rows changed. */
export async function clearPartnerNicknames(ctx: WriterCtx, coupleId: string): Promise<number> {
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId))
    .collect();
  const withNickname = members.filter((member) => member.partner_nickname !== undefined || member.nickname_revision !== undefined);
  for (const member of withNickname) {
    await ctx.db.patch(member._id, withUpdatedAt({ partner_nickname: undefined, nickname_revision: undefined }));
  }
  await clearSharedProfileNames(ctx, coupleId, members.map((member) => member.user_id));
  return withNickname.length;
}

/**
 * Port of `internal.end_relationship_for_pair`. Ends the pair's active couple,
 * marks the initiator as left and the partner as ended_notice_pending, writes a
 * relationship_ended sync event per member, and removes shared locations, together days and presence.
 * Returns false when the pair has no active couple.
 *
 * `reason` goes on the couple, which only the server reads, and on the initiator's event. The
 * partner's event carries `REASON_FOR_PARTNER`, so nothing the partner can read tells a block or
 * a report from a leave.
 */
export async function endRelationshipForPair(
  ctx: WriterCtx,
  pairId: string,
  initiatedByUserId: string,
  reason: RelationshipEndReason,
): Promise<boolean> {
  const couples = await ctx.db
    .query("couples")
    .withIndex("by_pair_id_status", (q) => q.eq("pair_id", pairId).eq("status", "active"))
    .collect();
  couples.sort((a, b) => (a.created_at < b.created_at ? 1 : a.created_at > b.created_at ? -1 : 0));
  const couple = couples[0];
  if (!couple) {
    return false;
  }

  const now = nowIso();
  const cleanupDeadline = addDaysToInstant(now, 30);
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id))
    .collect();
  const initiator = members.find((member) => member.user_id === initiatedByUserId);
  if (initiator?.status !== "active") {
    // The SQL raised after updating the couple row. The transaction rolled back, so nothing persists.
    return fail("42501", "initiating user is not an active member of the relationship");
  }

  // The live call ends first, while its row can still go in the couple chat.
  await endLiveCallOfCouple(ctx, couple.id);
  await retireEpoch(ctx, couple.id, now);
  // Any remaining short-lived tickets are unusable as soon as the couple
  // closes. Bound this work so a leave request can always proceed.
  const tickets = await ctx.db.query("legacy_media_uploads")
    .withIndex("by_couple_id", q => q.eq("couple_id", couple.id)).take(16);
  for (const ticket of tickets) await discardLegacyMediaTicket(ctx, ticket);
  for (const member of members) {
    const vault = await encryptionAccount(ctx, member.user_id);
    if (vault?.history_update?.couple_id === couple.id) {
      await ctx.db.patch(vault._id, { history_update: undefined });
    }
    const gift = await findFirstDayDraft(ctx, member.user_id);
    if (gift?.gift_couple_id === couple.id) await deleteFirstDayDraft(ctx, member.user_id);
  }
  await ctx.db.patch(
    couple._id,
    withUpdatedAt({ status: "ended" as const, ended_at: now, end_reason: reason, delete_after: cleanupDeadline }),
  );
  // Live drawing, game and call sockets opened before now close, and their tickets stop working.
  await ctx.scheduler.runAfter(0, internal.liveRelay.revoke_couple, { couple_id: couple.id, ended_at: now });
  await deleteLatestLocationsForCouple(ctx, couple.id);
  // The privacy text promises that the dates noted from location and visits go now, not at cleanup.
  await deleteCoupleTogetherDays(ctx, couple.id);
  await deleteCoupleRecaps(ctx, couple.id);
  await deleteHeartsForCouple(ctx, couple.id);
  // Battery and weather are about right now, so they end with the relationship.
  await deleteMemberStatusForCouple(ctx, couple.id);
  await deleteCoupleCallReports(ctx, couple.id);
  // A nickname is a private note about one person, so it ends with the relationship.
  await clearPartnerNicknames(ctx, couple.id);
  // Open game screens and typing dots of both partners go at once, and so does the partner's game on a Lock Screen.
  await removePresenceRooms(ctx, members.map((member) => member.user_id), `${couple.id}:`);
  await endCoupleGameActivities(ctx, couple.id);
  await ctx.db.patch(initiator._id, withUpdatedAt({ status: "left" as const, left_at: now }));
  for (const member of members) {
    if (member.user_id !== initiatedByUserId && member.status === "active") {
      await ctx.db.patch(member._id, withUpdatedAt({ status: "ended_notice_pending" as const }));
    }
  }

  const updated = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id))
    .collect();
  for (const member of updated) {
    await createRelationshipSyncEvent(ctx, {
      user_id: member.user_id,
      couple_id: couple.id,
      initiated_by_user_id: initiatedByUserId,
      event_kind: "relationship_ended",
      reason: member.user_id === initiatedByUserId ? reason : REASON_FOR_PARTNER[reason],
      relationship_status: "ended",
      member_status: member.status,
      ended_at: now,
      delete_after: cleanupDeadline,
      local_purge_scope: {
        relationship_content: "hide",
        location: "purge",
        widget_cache: "purge",
        pending_uploads: "review",
      },
    });
    // The partner's app may be closed, so its own purge can't run yet. The widgets fetch, get no
    // couple, and delete their cache, so the ex-partner's name and dates leave the Lock Screen.
    if (member.user_id !== initiatedByUserId) {
      await enqueueLockScreenRefreshForUser(ctx, { couple_id: couple.id, user_id: member.user_id, delay_seconds: 0 });
    }
    // Nothing waits for either of them any more, so the badge goes to zero on every phone.
    await queueBadgeUpdate(ctx, member.user_id);
  }
  return true;
}
