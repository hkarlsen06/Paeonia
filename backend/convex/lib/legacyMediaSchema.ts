import { defineTable } from "convex/server";
import { v } from "convex/values";

// A ticket holds the encrypted replacement until the same approved device has
// fetched and opened it. Never copy a legacy description, filename or digest here.
export const legacyMediaTables = {
  legacy_media_uploads: defineTable({
    id: v.string(),
    asset_id: v.string(),
    owner_user_id: v.string(),
    couple_id: v.optional(v.string()),
    partner_id: v.optional(v.string()),
    device_id: v.string(),
    epoch_id: v.optional(v.string()),
    source_version: v.string(),
    expires_at: v.number(),
    source_challenge: v.string(),
    storage_id: v.optional(v.id("_storage")),
    byte_size: v.optional(v.number()),
    sha256: v.optional(v.string()),
    encrypted_descriptor: v.optional(v.string()),
    shared_encrypted_descriptor: v.optional(v.string()),
    accessibility_text: v.optional(v.string()),
    sealed_bounds: v.optional(v.string()),
  })
    .index("by_uuid", ["id"])
    .index("by_asset_id", ["asset_id"])
    .index("by_owner_user_id", ["owner_user_id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_storage_id", ["storage_id"]),
};
