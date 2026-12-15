import { internal } from "../_generated/api";
import { listActiveMembers } from "./access";
import { isLegacyReceipt } from "./clientOperations";
import { getByUuid, withTouch, withUpdatedAt, type WriterCtx } from "./db";
import { encryptionAccount } from "./encryption";
import { choiceMetadata, nextChoice } from "./locationConsent";
import { findProfile } from "./profiles";
import { nowIso } from "./time";

/** Walk newest first, so inserts after enrollment cannot extend the walk.
 * The original status and sequence continue to deduplicate and supersede
 * writes. No request can match the replacement for the old digest. */
export async function retireOperationPage(ctx: WriterCtx, userId: string, cursor: string | null): Promise<void> {
  const page = await ctx.db.query("client_operations")
    .withIndex("by_user_id_created_at", q => q.eq("user_id", userId))
    .order("desc")
    .paginate({ cursor, numItems: 64, maximumBytesRead: 2_000_000 });
  for (const row of page.page) {
    if (!isLegacyReceipt(row) || row.request_hash === "retired") continue;
    await ctx.db.patch(row._id, withUpdatedAt({
      request_hash: "retired", response_hash: undefined, stored_response: undefined,
    }));
  }
  if (!page.isDone) {
    await ctx.scheduler.runAfter(0, internal.legacyRetirement.retire_operations, {
      user_id: userId, cursor: page.continueCursor,
    });
  }
}

/** An export can have thousands of staged files. Its expired status closes
 * existing links and makes the builder discard late parts immediately. */
export async function retireExportFiles(ctx: WriterCtx, exportId: string): Promise<void> {
  const row = await getByUuid(ctx, "data_exports", exportId);
  if (row && row.status !== "expired") return;
  // Parts also contain the array of original asset IDs, which can be large.
  const chunkLimit = 32;
  const partLimit = 4;
  const chunks = await ctx.db.query("data_export_chunks")
    .withIndex("by_export_id_part_number", q => q.eq("export_id", exportId)).take(chunkLimit);
  const parts = await ctx.db.query("data_export_parts")
    .withIndex("by_export_id_part_number", q => q.eq("export_id", exportId)).take(partLimit);
  for (const file of [...chunks, ...parts]) {
    if (file.storage_id && await ctx.db.system.get(file.storage_id)) await ctx.storage.delete(file.storage_id);
    await ctx.db.delete(file._id);
  }
  if (chunks.length === chunkLimit || parts.length === partLimit) {
    await ctx.scheduler.runAfter(0, internal.legacyRetirement.retire_export_files, { export_id: exportId });
  }
}

async function retireDownloads(ctx: WriterCtx, userId: string, alreadyEnrolled: boolean) {
  // Normally there is one live request. Older builds may have left more.
  const rows = await ctx.db.query("data_exports")
    .withIndex("by_user_id_created_at", q => q.eq("user_id", userId))
    .filter(q => q.or(q.eq(q.field("status"), "preparing"), q.eq(q.field("status"), "ready")))
    .collect();
  let cleaned = false;
  for (const row of rows) {
    if (alreadyEnrolled && row.device_assembly && row.scope_hash) continue;
    await ctx.db.patch(row._id, withUpdatedAt({ status: "expired" as const, scope_hash: undefined }));
    if (cleaned) await ctx.scheduler.runAfter(0, internal.legacyRetirement.retire_export_files, { export_id: row.id });
    else await retireExportFiles(ctx, row.id);
    cleaned = true;
  }
}

async function retireLiveState(
  ctx: WriterCtx, userId: string, activeCouple: string | null, role: "owner" | "legacyPartner" | "enrolledPartner",
) {
  const now = nowIso();
  const profile = await findProfile(ctx, userId);
  const enrolled = role === "enrolledPartner";
  const resetBattery = !enrolled || !profile?.battery_choice_at;
  if (profile && (profile.talk_status || resetBattery)) {
    await ctx.db.patch(profile._id, withTouch(profile, {
      talk_status: undefined,
      // A missing preference used to mean enabled. Only a new signed grant
      // can enable it, including on a second phone with a queued old choice.
      ...(resetBattery ? { shares_battery: false, battery_choice_at: nextChoice(profile.battery_choice_at, now) } : {}),
    }));
  }

  const inScope = (row: { couple_id: string }) => role === "owner" || row.couple_id === activeCouple;
  const statuses = await ctx.db.query("member_status")
    .withIndex("by_user_id", q => q.eq("user_id", userId)).collect();
  for (const row of statuses.filter(inScope)) {
    if (enrolled && (row.sealed_battery || row.sealed_talk)) {
      await ctx.db.patch(row._id, withUpdatedAt({ battery: undefined, weather: undefined }));
    } else {
      await ctx.db.delete(row._id);
    }
  }

  const fixes = await ctx.db.query("latest_partner_locations")
    .withIndex("by_user_id_updated_at", q => q.eq("user_id", userId)).collect();
  const lastFix = new Map<string, string>();
  for (const fix of fixes.filter(inScope)) {
    if (enrolled && fix.sealed_fix) {
      await ctx.db.patch(fix._id, { latitude: undefined, longitude: undefined, accuracy_m: undefined });
      continue;
    }
    lastFix.set(fix.couple_id, fix.captured_at);
    await ctx.db.delete(fix._id);
  }
  const choices = await ctx.db.query("location_sharing_preferences")
    .withIndex("by_user_id", q => q.eq("user_id", userId)).collect();
  for (const choice of choices.filter(inScope)) {
    if (enrolled && choice.choice_at && !lastFix.has(choice.couple_id)) continue;
    await ctx.db.patch(choice._id, withUpdatedAt({
      ...choiceMetadata(choice, false, undefined, now, lastFix.get(choice.couple_id)),
      is_enabled: false, enabled_at: undefined, disabled_at: now, paused_until: undefined,
      updates_while_closed: false, consent_version: undefined,
      location_permission: undefined, device_state_reported_at: undefined,
    }));
  }
  if (activeCouple && !choices.some(choice => choice.couple_id === activeCouple)) {
    // An offline opt-in may never have reached the server. Establish a
    // boundary even if the first choice arrives only after enrollment.
    await ctx.db.insert("location_sharing_preferences", {
      couple_id: activeCouple, user_id: userId, is_enabled: false, updates_while_closed: false,
      ...choiceMetadata(null, false, undefined, now, lastFix.get(activeCouple)),
      source: "foreground_open", disabled_at: now, created_at: now, updated_at: now,
    });
  }
}

/** Called in the first vault transaction. Only transient copies and
 * previously implicit sharing change here. Authored history stays in place
 * for its owner's separately authorized device import. */
export async function retireLegacyDerivatives(
  ctx: WriterCtx, userId: string, coupleId: string | null,
): Promise<void> {
  const members = coupleId ? await listActiveMembers(ctx, coupleId) : [];
  const current = members.some(member => member.user_id === userId) ? coupleId : null;
  await retireLiveState(ctx, userId, current, "owner");
  await retireDownloads(ctx, userId, false);
  const partner = current && members.find(member => member.user_id !== userId);
  if (partner) {
    const enrolled = await encryptionAccount(ctx, partner.user_id);
    await retireLiveState(ctx, partner.user_id, current, enrolled ? "enrolledPartner" : "legacyPartner");
    await retireDownloads(ctx, partner.user_id, !!enrolled);
  }
  await retireOperationPage(ctx, userId, null);
}
