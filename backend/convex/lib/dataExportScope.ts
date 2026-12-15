import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import { requestHash } from "./crypto";
import { getByUuid, type ReaderCtx } from "./db";
import { currentEncryptionEpoch, encryptionAccount, encryptionRequired } from "./encryption";
import { nowIso } from "./time";

export type ExportScope = { all: string[]; active: string[]; partners: Record<string, string> };

/** Historic rows belong to their author only until the cleanup deadline, even when the cleanup job runs late. */
export async function exportCoupleScope(ctx: ReaderCtx, userId: string): Promise<ExportScope> {
  const memberships = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId))
    .collect();
  const all: string[] = [];
  const active: string[] = [];
  const partners: Record<string, string> = {};
  const now = nowIso();
  for (const member of memberships) {
    const couple = await getByUuid(ctx, "couples", member.couple_id);
    if (!couple || couple.purged_at || couple.cleanup_started_at || (couple.delete_after && couple.delete_after <= now)) continue;
    all.push(couple.id);
    if (member.status === "active" && couple.status === "active") {
      const partner = (await listActiveMembers(ctx, couple.id)).find((other) => other.user_id !== userId);
      if (partner) partners[couple.id] = partner.user_id;
      active.push(couple.id);
    }
  }
  return { all: all.sort(), active: active.sort(), partners };
}

/** A restored couple may have its old id but needs a new grant. Bind each request to this membership period. */
export async function exportAuthority(ctx: ReaderCtx, userId: string) {
  const [scope, account, change] = await Promise.all([
    exportCoupleScope(ctx, userId),
    encryptionAccount(ctx, userId),
    ctx.db.query("relationship_sync_events")
      .withIndex("by_user_id_created_at_id", (q) => q.eq("user_id", userId))
      .order("desc")
      .filter((q) => q.or(
        q.eq(q.field("event_kind"), "relationship_started"),
        q.eq(q.field("event_kind"), "relationship_ended"),
        q.eq(q.field("event_kind"), "relationship_deleted"),
      ))
      .first(),
  ]);
  const epochs = await Promise.all(scope.active.map(async (id) => {
    const epoch = await currentEncryptionEpoch(ctx, id);
    return [id, epoch?.id ?? null, epoch?.accepted_by ?? null];
  }));
  const hash = await requestHash([userId, account?.archive_id ?? null, change?.id ?? null, scope.all, scope.partners, epochs]);
  return { hash, encrypted: account !== null || await encryptionRequired(ctx, userId) };
}

export async function hasExportAuthority(ctx: ReaderCtx, row: Doc<"data_exports">): Promise<boolean> {
  if (!row.scope_hash || (row.status === "ready" && (row.expires_at ?? "") <= nowIso())) return false;
  const current = await exportAuthority(ctx, row.user_id);
  return row.scope_hash === current.hash && (!current.encrypted || row.device_assembly === true);
}
