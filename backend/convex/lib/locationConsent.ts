import type { Doc } from "../_generated/dataModel";
import { sha256Hex } from "./crypto";
import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import { fail } from "./errors";
import { addMs } from "./time";

type Preference = Doc<"location_sharing_preferences">;

/** Every explicit choice advances the server's version, even two choices in one millisecond. */
export function nextChoice(previous: string | undefined, now: string) {
  return previous && previous >= now ? addMs(previous, 1) : now;
}

export function choiceVersion(choice: string | undefined) {
  return choice ? Date.parse(choice) : "-";
}

/** Empty signed messages authorize a particular action on the exact choice the person saw.
 * No reusable bearer grant or signature goes in an operation receipt. */
export async function requireApproval(
  ctx: ReaderCtx, userId: string, coupleId: string, approval: string | undefined,
  kind: "location_consent" | "location_background" | "member_battery_consent",
  fields: (string | number)[],
) {
  if (!approval) return refuseEncryption();
  return requireSealed(ctx, approval, {
    userId, coupleId, kind, object: userId, revision: await sha256Hex(fields.join("\n")), audience: "s", maxBytes: 0,
  });
}

export function preferenceRow(row: Preference) {
  return {
    couple_id: row.couple_id,
    user_id: row.user_id,
    is_enabled: row.is_enabled,
    enabled_at: row.enabled_at ?? null,
    disabled_at: row.disabled_at ?? null,
    paused_until: row.paused_until ?? null,
    choice_at: row.choice_at ?? null,
    updated_at: row.updated_at,
  };
}

export function isPriorGrant(
  existing: Preference | null, expected: string | undefined, createdAt: string, now: string,
) {
  if (createdAt > addMs(now, 5 * 60_000)) return fail("23514", "location choice time is out of range");
  if (expected !== existing?.choice_at) return true;
  // An offline outbox might only learn the server version when reconnecting. Reading that
  // version must not turn a previously queued choice into a fresh grant after an opt-out.
  return !!existing?.choice_at && createdAt < existing.choice_at;
}

/** A pause freezes the shared pin but excludes queued fixes from the paused interval. An
 * early resume shortens the boundary. Taking consent back also covers a fast device clock. */
export function choiceMetadata(
  existing: Preference | null, enabled: boolean, pause: string | undefined, now: string, lastFix?: string,
) {
  const choice_at = nextChoice(existing?.choice_at, now);
  let rejected_through = existing?.rejected_through;
  if (!enabled) {
    rejected_through = lastFix && lastFix > now ? lastFix : now;
    if (existing?.rejected_through && !existing.paused_until && existing.rejected_through > rejected_through) {
      rejected_through = existing.rejected_through;
    }
  } else if (pause) {
    rejected_through = pause;
  } else if (existing?.paused_until && existing.paused_until > now) {
    rejected_through = now;
  }
  return { choice_at, rejected_through };
}
