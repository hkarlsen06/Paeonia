import type { Doc } from "../_generated/dataModel";
import type { QueryCtx } from "../_generated/server";
import {
  type CoupleEntitlement,
  type ResolvedEntitlement,
  resolveCurrentCoupleEntitlement,
  resolveUserEntitlement,
} from "./access";
import { resolveCurrentUserForSnapshot } from "./auth";
import { getByUuid } from "./db";
import { getCurrentRelationshipState } from "./relationshipState";
import { restoreRequestFor } from "./relationshipRestore";

/**
 * The row `access:get_access_snapshot` returns and `identity:launch` embeds. A
 * banned account gets `account_status: "banned"` and nothing else, so the app
 * shows the closed-account screen. Everyone else needs a signed-in, active user.
 */
export async function readAccessSnapshot(
  ctx: QueryCtx,
  preloaded?: { userId: string; isBanned: boolean; ownProfile?: Doc<"profiles"> | null },
) {
  let userId: string;
  if (preloaded) {
    if (preloaded.isBanned) {
      return {
        account_status: "banned",
        user_entitlement: null,
        couple_entitlement: null,
        relationship_state: null,
        restore_request: null,
      };
    }
    userId = preloaded.userId;
  } else {
    const resolved = await resolveCurrentUserForSnapshot(ctx);
    if (resolved.status === "banned") {
      return {
        account_status: "banned",
        user_entitlement: null,
        couple_entitlement: null,
        relationship_state: null,
        restore_request: null,
      };
    }
    userId = resolved.userId;
  }

  const [own, memberships, restoreRequest] = await Promise.all([
    resolveUserEntitlement(ctx, userId),
    ctx.db
      .query("couple_members")
      .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId))
      .collect(),
    restoreRequestFor(ctx, userId),
  ]);

  const uniqueCoupleIds = [...new Set(memberships.map((m) => m.couple_id))];
  const loadedCouples = await Promise.all(uniqueCoupleIds.map((id) => getByUuid(ctx, "couples", id)));
  const couplesById = new Map<string, Doc<"couples"> | null>();
  for (let i = 0; i < uniqueCoupleIds.length; i += 1) {
    couplesById.set(uniqueCoupleIds[i]!, loadedCouples[i] ?? null);
  }

  let currentActiveCouple: Doc<"couples"> | null = null;
  for (const member of memberships) {
    if (member.status !== "active") continue;
    const couple = couplesById.get(member.couple_id);
    if (couple && couple.status === "active" && (!currentActiveCouple || couple.created_at > currentActiveCouple.created_at)) {
      currentActiveCouple = couple;
    }
  }

  const [coupleEntitlement, relationshipState] = await Promise.all([
    resolveCurrentCoupleEntitlement(ctx, userId, { couple: currentActiveCouple, ownEntitlement: own }),
    getCurrentRelationshipState(ctx, userId, {
      memberships,
      couplesById,
      ...(preloaded && "ownProfile" in preloaded ? { ownProfile: preloaded.ownProfile } : {}),
    }),
  ]);

  return {
    account_status: "active",
    user_entitlement: own,
    couple_entitlement: forViewer(coupleEntitlement, own),
    relationship_state: relationshipState,
    // Someone used this person's invite and asked to bring back what the two had.
    restore_request: restoreRequest,
  };
}

/**
 * A failed payment is the payer's to fix, so only the payer learns of it. Their own
 * `user_entitlement` says `grace`, and a partner whose own payment is fine sees the couple's
 * access as plain `active`.
 */
function forViewer(couple: CoupleEntitlement | null, own: ResolvedEntitlement): CoupleEntitlement | null {
  if (couple?.status !== "grace" || couple.covering_user_id === own.user_id || own.status === "grace") return couple;
  return { ...couple, status: "active" };
}
