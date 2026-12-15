import { listActiveMembers } from "./access";
import type { ClientOperationInput } from "./clientOperations";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx } from "./db";
import { currentEncryptionEpoch, encryptionAccount, refuseEncryption, requireUnbrokenPair } from "./encryption";

/** A restored relationship may reuse both member rows. Require continuity
 * since the original signed epoch even when no operation ledger row exists. */
export async function requireContinuousMembership(
  ctx: ReaderCtx, userId: string, coupleId: string, previousEpoch: string,
) {
  const [prior, current, members] = await Promise.all([
    getByUuid(ctx, "encryption_epochs", previousEpoch),
    currentEncryptionEpoch(ctx, coupleId), listActiveMembers(ctx, coupleId),
  ]);
  if (!prior?.accepted_by || !prior.acceptance || prior.couple_id !== coupleId ||
      !current?.accepted_by || !current.acceptance || current.generation < prior.generation ||
      (current.id !== previousEpoch && prior.ended_at === undefined) ||
      members.length !== 2 || !members.some(row => row.user_id === userId) ||
      !members.some(row => row.user_id === prior.creator_id)) return refuseEncryption();
  await requireUnbrokenPair(ctx, prior);
}

// Only final writes can resolve a queue entry. In particular a media
// reservation or a finalized upload is never a receipt for a post.
const personal = new Set(["save_first_day_answer", "save_first_day_drawing", "set_first_day_started_on"]);
const shared = new Set([
  "act_on_view_once_message", "add_story_line", "attach_memory_media",
  "create_couple_thread_with_message", "create_daily_question_thread_with_message",
  "create_game_thread_with_message", "create_memory", "create_memory_thread_with_message",
  "create_story_thread_with_message", "decline_call_with_reply", "delete_countdown", "delete_guess_my_spot_round",
  "delete_letter", "delete_memory_note", "delete_story", "delete_thread_message",
  "delete_together_item", "delete_visit", "dismiss_visit_memory_prompt", "edit_letter",
  "give_up_round", "guess_consensio_spot", "hide_memory", "lock_mind_meld_word",
  "make_board_game_move", "name_story", "piccante_bite", "piccante_hide", "piccante_rematch",
  "piccante_seen", "piccante_size", "piccante_sniff", "pick_draw_word", "place_consensio_spot",
  "post_story", "remove_memory_media", "remove_widget_photo", "reopen_drawing", "save_countdown",
  "save_together_item", "save_visit", "send_guess_my_spot_photo", "send_hearts", "send_letter",
  "send_thread_message", "send_widget_photo", "set_birthday", "set_couple_started_on", "set_memory_place",
  "set_note", "set_reaction", "set_together_item_done", "start_board_game_rematch", "start_story",
  "submit_daily_answer", "submit_drawing", "submit_exquisite_corpse_part", "submit_guess",
  "submit_guess_my_spot_guess", "submit_topic_answer", "submit_widget_drawing_revision", "update_daily_answer_text",
  "update_location_sharing_preference", "update_media_accessibility_text", "update_memory", "upsert_memory_note",
]);

/** An accepted epoch proves which two accounts were paired at commit. The
 * membership stamp deliberately survives key rotation. The owner is first,
 * independent of query order and which partner proposed the epoch. */
export async function receiptMembership(
  ctx: ReaderCtx, userId: string,
  operation: Pick<ClientOperationInput, "client_operation_id" | "client_id" | "client_sequence" | "operation_kind">,
) {
  const { operation_kind: kind, client_operation_id: id, client_id: client, client_sequence: sequence } = operation;
  if (!personal.has(kind) && !shared.has(kind)) return null;
  const [account, active] = await Promise.all([
    encryptionAccount(ctx, userId),
    ctx.db.query("couple_members").withIndex("by_user_id_status_couple_id", q =>
      q.eq("user_id", userId).eq("status", "active")).take(2),
  ]);
  if (!account) return null;
  if (personal.has(kind)) {
    if (active.length) return null;
    return { coupleId: null, stamp: await sha256Hex(["personal1", userId, id, client, sequence, kind].join("\n")) };
  }
  if (active.length !== 1 || active[0].left_at !== undefined) return null;
  const own = active[0];
  const coupleId = own.couple_id;
  const [members, epoch] = await Promise.all([
    listActiveMembers(ctx, coupleId), currentEncryptionEpoch(ctx, coupleId),
  ]);
  const peer = members.find(member => member.user_id !== userId);
  if (members.length !== 2 || !peer || peer.left_at !== undefined || !epoch?.accepted_by) return null;
  const other = await encryptionAccount(ctx, peer.user_id);
  const creator = epoch.creator_id === userId;
  if (!other || (!creator && epoch.creator_id !== peer.user_id) ||
      epoch.creator_archive_id !== (creator ? account.archive_id : other.archive_id) ||
      epoch.partner_archive_id !== (creator ? other.archive_id : account.archive_id)) return null;
  const stamp = await sha256Hex([
    "pair1", coupleId, userId, own._id, peer.user_id, peer._id, id, client, sequence, kind,
  ].join("\n"));
  return { coupleId, stamp };
}
