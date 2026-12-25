import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { query } from "./_generated/server";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserIdIncludingBanned } from "./lib/auth";
import { hasExportAuthority } from "./lib/dataExportScope";
import { getByUuid, type ReaderCtx } from "./lib/db";
import { currentOwnerBackup, encryptionAccount, verifySignature } from "./lib/encryption";
import { uuidArg } from "./lib/ids";

// The live status of "Download my data". It has its own small module, because the app subscribes to
// it while Privacy and safety is open and Convex loads every import of a module on each run.
// dataExport.ts has the rest.

export function exportRow(row: Doc<"data_exports">) {
  return {
    id: row.id,
    user_id: row.user_id,
    // Released builds (v1.0.0 and later) require this field. Every download is assembled on the phone.
    device_assembly: true,
    status: row.status,
    progress: row.progress,
    include_files: row.include_files,
    created_at: row.created_at,
    ready_at: row.ready_at ?? null,
    expires_at: row.expires_at ?? null,
    part_count: row.part_count,
    byte_size: row.byte_size,
    row_count: row.row_count,
    file_count: row.file_count,
    skipped_file_count: row.skipped_file_count,
    error_code: row.error_code ?? null,
  };
}

export async function latestExport(ctx: ReaderCtx, userId: string): Promise<Doc<"data_exports"> | null> {
  return await ctx.db
    .query("data_exports")
    .withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId))
    .order("desc")
    .first();
}

/** The person's newest download, or null when they never asked. The app subscribes to this. */
export const get_data_export = query({
  args: {},
  handler: async (ctx) => {
    const row = await latestExport(ctx, await requireUserIdIncludingBanned(ctx));
    if (!row) return null;
    const expired = (row.status === "ready" || row.status === "preparing") && !(await hasExportAuthority(ctx, row));
    // A closed account has no live key directory. Give the app just the public locator it
    // needs to choose a local device key, including after an archive rotation.
    const owner = !expired && row.status === "ready" ? await closedAccount(ctx, row.user_id) : null;
    return {
      ...exportRow(expired ? { ...row, status: "expired" } : row),
      ...(owner ? { owner_archive_id: owner.archive_id } : {}),
    };
  },
});

async function closedAccount(ctx: ReaderCtx, userId: string) {
  const user = await getByUuid(ctx, "users", userId);
  return user?.banned_at ? encryptionAccount(ctx, userId) : null;
}

/** A closed account may recover only its own copy, on an already approved installation.
 * The current encrypted backup authenticates the public signing history for older rows.
 * This projection deliberately omits pairing, requests, migration and recovery commands. */
export const get_export_keys = query({
  args: {
    p_export_id: v.string(), p_archive_id: v.string(), p_device_id: v.string(), p_signature: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserIdIncludingBanned(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const row = await latestExport(ctx, userId);
    if (!row || row.status !== "ready" || row.id !== uuidArg(args.p_export_id)) return null;
    const account = await closedAccount(ctx, userId);
    if (!account || account.archive_id !== uuidArg(args.p_archive_id)) return null;
    const device = await getByUuid(ctx, "encryption_devices", uuidArg(args.p_device_id));
    if (!device || device.revoked_at || device.user_id !== userId || device.archive_id !== account.archive_id) return null;
    const message = ["export-owner1", userId, row.id, account.archive_id, device.id].join(".");
    await verifySignature(device.signing_key, message, args.p_signature);
    if (!(await hasExportAuthority(ctx, row))) return null;

    const accounts = await ctx.db.query("encryption_accounts")
      .withIndex("by_user_current", (q) => q.eq("user_id", userId)).collect();
    const devices = await ctx.db.query("encryption_devices")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId)).collect();
    return {
      user_id: userId,
      accounts: accounts.map((item) => ({
        user_id: userId, archive_id: item.archive_id, generation: item.generation, predecessor: item.predecessor,
        signing_key: item.signing_key, agreement_key: item.agreement_key,
        ...(item._id === account._id
          ? currentOwnerBackup(item)
          : { superseded_at: item.superseded_at }),
      })),
      devices: devices.map((item) => ({
        user_id: userId, archive_id: item.archive_id, id: item.id,
        signing_key: item.signing_key, agreement_key: item.agreement_key, certificate: item.certificate,
        ...(item.revoked_at ? { revoked_at: item.revoked_at } : {}),
      })),
    };
  },
});
