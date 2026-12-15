import { v } from "convex/values";
import { internalMutation } from "./_generated/server";
import { encryptionAccount } from "./lib/encryption";
import { retireExportFiles, retireOperationPage } from "./lib/legacyRetirement";

export const retire_operations = internalMutation({
  args: { user_id: v.string(), cursor: v.string() },
  handler: async (ctx, { user_id, cursor }): Promise<void> => {
    if (await encryptionAccount(ctx, user_id)) await retireOperationPage(ctx, user_id, cursor);
  },
});

export const retire_export_files = internalMutation({
  args: { export_id: v.string() },
  handler: async (ctx, { export_id }): Promise<void> => retireExportFiles(ctx, export_id),
});
