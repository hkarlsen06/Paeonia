import { defineTable } from "convex/server";
import { v } from "convex/values";

export const publicAccount = v.object({
  generation: v.number(),
  predecessor: v.string(),
  user_id: v.string(),
  archive_id: v.string(),
  signing_key: v.string(),
  agreement_key: v.string(),
});

export const installation = v.object({
  user_id: v.string(),
  archive_id: v.string(),
  id: v.string(),
  signing_key: v.string(),
  agreement_key: v.string(),
});

export const certificate = v.object({
  ...installation.fields,
  certificate: v.string(),
});

export const approvalScope = v.union(v.literal("personal"), v.literal("released"), v.literal("history"));
export const vaultInstallation = v.object({
  kind: v.union(v.literal("create"), v.literal("rotate"), v.literal("abandon"), v.literal("released")),
  device_id: v.string(),
  proof: v.string(),
  previous_device_id: v.optional(v.string()),
  previous_signature: v.optional(v.string()),
  request_hash: v.optional(v.string()),
});
export const encryptionTables = {
  encryption_accounts: defineTable({
    ...publicAccount.fields,
    installation: v.optional(vaultInstallation),
    history_id: v.optional(v.string()),
    history_update: v.optional(v.object({
      couple_id: v.string(), grant_id: v.optional(v.string()), receipt: v.string(),
    })),
    import_phase: v.optional(v.union(v.literal("offered"), v.literal("active"), v.literal("complete"))),
    import_revision: v.optional(v.string()),
    import_progress: v.optional(v.object({
      device: v.string(),
      couple_id: v.optional(v.string()),
      epoch_id: v.optional(v.string()),
      nonce: v.string(),
      source: v.string(),
      cursor: v.optional(v.string()),
      converted: v.number(),
      unavailable: v.number(),
    })),
    // Required by the signed install command. Only the current account serves a backup.
    backup: v.optional(v.string()),
    signature: v.optional(v.string()),
    created_at: v.string(),
    superseded_at: v.optional(v.string()),
  })
    .index("by_archive_id", ["archive_id"])
    .index("by_user_current", ["user_id", "superseded_at"]),

  encryption_devices: defineTable({
    ...certificate.fields,
    created_at: v.string(),
    revoked_at: v.optional(v.string()),
  })
    .index("by_uuid", ["id"])
    .index("by_user_id", ["user_id"])
    .index("by_archive_id", ["archive_id"]),

  partner_check_choices: defineTable({
    couple_id: v.string(),
    scope: v.string(),
    id: v.string(),
    device_id: v.string(),
    archive_id: v.string(),
    partner_archive_id: v.string(),
    sealed: v.string(),
    expires_at: v.string(),
  }).index("by_couple_id", ["couple_id"]),

  encryption_requests: defineTable({
    id: v.string(),
    user_id: v.string(),
    archive_id: v.string(),
    device: installation,
    commitment: v.string(),
    scope: approvalScope,
    challenge: v.string(),
    couple_id: v.optional(v.string()),
    epoch_id: v.optional(v.string()),
    approver_id: v.string(),
    approver_archive_id: v.string(),
    created_at: v.string(),
    expires_at: v.string(),
    approval: v.optional(v.string()),
    history_id: v.optional(v.string()),
    approved_by: v.optional(v.string()),
    signature: v.optional(v.string()),
    consumed_at: v.optional(v.string()),
  })
    .index("by_uuid", ["id"])
    .index("by_user_id", ["user_id"])
    .index("by_approver_time", ["approver_id", "expires_at"])
    .index("by_couple_id", ["couple_id"])
    .index("by_expires_at", ["expires_at"]),

  // Only the recipient of an approved transfer can recover the page key.
  // An interrupted upload expires with its single-use device request.
  encryption_history_pages: defineTable({
    user_id: v.string(),
    couple_id: v.string(),
    request_id: v.string(),
    grant_id: v.string(),
    page: v.number(),
    packet: v.string(),
    expires_at: v.optional(v.string()),
  })
    .index("by_grant_page", ["grant_id", "page"])
    .index("by_user_id", ["user_id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_expires_at", ["expires_at"]),

  encryption_epochs: defineTable({
    generation: v.number(),
    predecessor: v.string(),
    id: v.string(),
    couple_id: v.string(),
    creator_id: v.string(),
    creator_archive_id: v.string(),
    partner_archive_id: v.string(),
    sender_device_id: v.string(),
    envelope: v.string(),
    signature: v.string(),
    created_at: v.string(),
    sender_evidence: v.optional(certificate),
    acceptance_evidence: v.optional(certificate),
    accepted_by: v.optional(v.string()),
    acceptance: v.optional(v.string()),
    ended_at: v.optional(v.string()),
  })
    .index("by_uuid", ["id"])
    .index("by_couple_generation", ["couple_id", "generation"])
    .index("by_couple_current", ["couple_id", "ended_at"]),
};
