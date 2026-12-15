import type { Doc } from "../_generated/dataModel";
import { assertNoPendingAccountDeletion } from "./accountDeletion";
import { requestHash, sha256Hex } from "./crypto";
import type { ReaderCtx, WriterCtx } from "./db";
import { encryptionRequired } from "./encryption";
import { checkViolation, fail } from "./errors";
import { stableStringify } from "./json";
import { newUuid } from "./ids";
import { receiptMembership } from "./operationReceipts";
import { consumeRateLimit } from "./rateLimits";
import { nowIso } from "./time";

export type ClientOperationInput = {
  client_operation_id: string;
  client_id: string;
  client_sequence: number;
  local_created_at: string;
  operation_kind: string;
  idempotency_scope: string;
  /** The request fields the SQL function hashed. Hashed with a stable JSON encoding. */
  request: unknown;
};

// The prefix is assigned by the server in the same transaction as the write.
// Timestamps cannot distinguish an old receipt from an encrypted write which
// committed in the same millisecond as enrollment.
const protectedPrefix = "p1:";
const supportReport = (kind: string) => kind === "send_problem_report" || kind === "submit_content_report";

export function isLegacyReceipt(row: Doc<"client_operations">): boolean {
  return !supportReport(row.operation_kind) && !row.request_hash.startsWith(protectedPrefix);
}

/** An unenrolled partner may leave the couple and return to legacy access.
 * That cannot reopen a receipt from the former relationship. The leave and
 * pairing receipts themselves contain only lifecycle results. */
async function belongsToFormerRelationship(ctx: ReaderCtx, row: Doc<"client_operations">) {
  if (row.idempotency_scope === "relationship_lifecycle" || row.idempotency_scope === "pairing_invites") return false;
  return !!await ctx.db.query("relationship_sync_events")
    .withIndex("by_user_id_created_at_id", q => q.eq("user_id", row.user_id).gte("created_at", row.created_at))
    .filter(q => q.and(
      q.gt(q.field("_creationTime"), row._creationTime),
      q.or(q.eq(q.field("event_kind"), "relationship_ended"), q.eq(q.field("event_kind"), "relationship_deleted")),
    )).first();
}

/**
 * Port of `begin_client_operation` + `complete_client_operation`.
 *
 * A mutation is one transaction, so begin, the work, and complete commit
 * together. If `work` throws, the whole mutation rolls back and no operation
 * row remains, so the client can retry.
 *
 * Returns the stored response. On a replay of a succeeded operation that is the
 * response saved by the first run and `work` does not run. The stored value must
 * be JSON (use null for void). Callers map the stored value to their return
 * value, because a replay may need a different shape than the first run.
 *
 * A new operation takes from the user's `clientOperation` bucket, because its row is kept for 30
 * days. A replay inserts nothing and costs nothing.
 */
export async function runClientOperation<T>(
  ctx: WriterCtx,
  userId: string,
  input: ClientOperationInput,
  work: () => Promise<T>,
): Promise<T> {
  if (!input.client_operation_id || !input.client_id) {
    fail("23514", "client operation identifiers are required");
  }

  const hash = await requestHash(input.request);
  // Evaluate on replay and at completion. A join or leave can change the
  // caller's policy within this very operation. Reports disclosed to support
  // only return the reporter's ticket ID.
  const receiptHash = async () => !supportReport(input.operation_kind) && await encryptionRequired(ctx, userId)
    ? protectedPrefix + hash : hash;
  const existing = await ctx.db
    .query("client_operations")
    .withIndex("by_user_id_client_operation_id", (q) =>
      q.eq("user_id", userId).eq("client_operation_id", input.client_operation_id),
    )
    .unique();

  if (existing) {
    if (existing.operation_kind !== input.operation_kind || existing.request_hash !== await receiptHash() ||
        (isLegacyReceipt(existing) && await belongsToFormerRelationship(ctx, existing))) {
      fail("23505", "client operation replay hash mismatch");
    }
    if (existing.status === "succeeded") {
      return (existing.stored_response ?? null) as T;
    }
    fail("55P03", "client operation is already in progress");
  }

  await assertNoPendingAccountDeletion(ctx, userId);
  assertClientOperationChecks(input);
  await consumeRateLimit(ctx, "clientOperation", userId);

  const now = nowIso();
  const rowId = await ctx.db.insert("client_operations", {
    id: newUuid(),
    user_id: userId,
    client_operation_id: input.client_operation_id,
    client_id: input.client_id,
    client_sequence: input.client_sequence,
    local_created_at: input.local_created_at,
    operation_kind: input.operation_kind,
    idempotency_scope: input.idempotency_scope,
    request_hash: hash,
    status: "started",
    attempt_count: 1,
    last_attempt_at: now,
    created_at: now,
    updated_at: now,
  });

  const result = await work();
  const stored = (result === undefined ? null : result) as unknown;
  const completedAt = nowIso();
  const request = await receiptHash();
  const response = await sha256Hex(stableStringify(stored ?? {}));
  // Keep normal replay matching unchanged. Only a receipt with a verified
  // membership at commit is eligible for a separate acknowledgment later.
  const membership = request.startsWith(protectedPrefix) ? await receiptMembership(ctx, userId, input) : null;
  // Only durable protected edits that can be confirmed from this ledger
  // use the phone's local creation time to bound a future retry. Do not
  // stamp a write that would still look new after server-side expiry.
  // Accept half a day of positive skew within the client's 29-day
  // replay limit. The ledger survives for 30 days from commit.
  const localTime = Date.parse(input.local_created_at);
  const withdrawal = input.operation_kind === "update_location_sharing_preference" &&
    typeof input.request === "object" && input.request !== null &&
    "is_enabled" in input.request && input.request.is_enabled === false;
  if (membership && !withdrawal && (!Number.isFinite(localTime) || localTime > Date.now() + 12 * 3_600_000)) {
    return fail("55P03", "operation time is ahead");
  }
  await ctx.db.patch(rowId, {
    status: "succeeded",
    completed_at: completedAt,
    request_hash: request,
    stored_response: stored,
    response_hash: membership ? "r1:" + membership.stamp + ":" + response : response,
    updated_at: completedAt,
  });
  return result;
}

/**
 * True when the same phone already finished a later operation in the same scope. A queued
 * write can be retried after a newer write from that phone went through, and must not
 * overwrite it. Call inside `runClientOperation`'s work and return the current state instead.
 */
export async function isSupersededClientOperation(
  ctx: ReaderCtx,
  userId: string,
  input: ClientOperationInput,
): Promise<boolean> {
  // A row in another status than succeeded only exists inside its own mutation, so the first later
  // row decides.
  const later = await ctx.db
    .query("client_operations")
    .withIndex("by_user_id_idempotency_scope_client_id_client_sequence", (q) =>
      q
        .eq("user_id", userId)
        .eq("idempotency_scope", input.idempotency_scope)
        .eq("client_id", input.client_id)
        .gt("client_sequence", input.client_sequence),
    )
    .first();
  return later?.status === "succeeded";
}

function assertClientOperationChecks(input: ClientOperationInput): void {
  if (!(input.client_sequence > 0)) {
    checkViolation("client_operations", "client_operations_client_sequence_check");
  }
  if (input.operation_kind.length < 1 || input.operation_kind.length > 120) {
    checkViolation("client_operations", "client_operations_operation_kind_check");
  }
  if (input.idempotency_scope.length < 1 || input.idempotency_scope.length > 160) {
    checkViolation("client_operations", "client_operations_idempotency_scope_check");
  }
}
