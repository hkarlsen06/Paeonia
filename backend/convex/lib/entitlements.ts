import type { Doc } from "../_generated/dataModel";
import { getByUuid, withUpdatedAt, type ReaderCtx, type WriterCtx } from "./db";
import { nowIso } from "./time";

/** One row of the SQL `user_entitlements` view. */
export type EntitlementRow = {
  user_id: string;
  source: string;
  status: string;
  product_id: string | null;
  current_period_end: string | null;
  /** True for a subscription that renews by itself. A grant never renews, and a lifetime grant has no end. */
  will_renew: boolean;
  /** When an App Store subscription was first bought. Null for a grant. */
  subscribed_since: string | null;
  updated_at: string;
};

/** Result of `resolve_user_entitlement`. Fields other than user_id and is_entitled are null when the user has no entitlement rows. */
export type ResolvedEntitlement = {
  user_id: string;
  is_entitled: boolean;
  source: string | null;
  status: string | null;
  product_id: string | null;
  /** "monthly" or "yearly" for a subscription product. Null for grants without a product. */
  billing_period: string | null;
  current_period_end: string | null;
  will_renew: boolean;
  /**
   * When the App Store subscription behind this entitlement was first bought. The app counts the
   * six-month notice from it (`AccessNotice`), as `lib/subscriptionNotices.ts` does for the push.
   */
  subscribed_since: string | null;
  updated_at: string | null;
};

function storekitRow(tx: Doc<"storekit_transactions">): EntitlementRow {
  return {
    user_id: tx.user_id,
    source: "storekit",
    status: tx.status,
    product_id: tx.product_id,
    current_period_end: tx.expires_at ?? null,
    will_renew: tx.auto_renew_off !== true,
    subscribed_since: tx.original_purchased_at ?? null,
    updated_at: tx.updated_at,
  };
}

function grantRow(grant: Doc<"entitlement_grants">, now: string): EntitlementRow {
  const source =
    grant.grant_kind === "lifetime"
      ? "lifetime_grant"
      : grant.grant_kind === "review"
        ? "review_grant"
        : "test_grant";
  let status: string;
  if (grant.status === "revoked") {
    status = "revoked";
  } else if (grant.status === "expired") {
    status = "expired";
  } else if (grant.expires_at !== undefined && grant.expires_at <= now) {
    status = "expired";
  } else if (grant.grant_kind === "lifetime") {
    status = "lifetime";
  } else {
    status = "active";
  }
  return {
    user_id: grant.user_id,
    source,
    status,
    product_id: grant.product_id ?? null,
    current_period_end: grant.expires_at ?? null,
    will_renew: false,
    subscribed_since: null,
    updated_at: grant.updated_at,
  };
}

/** Transaction statuses that can grant access. Only the newest rows of these decide whether a user is entitled. */
const LIVE_STATUSES = ["active", "grace"] as const;
const OTHER_STATUSES = ["billing_retry", "expired", "revoked", "refunded"] as const;

async function listLiveGrantingRows(
  ctx: ReaderCtx,
  userId: string,
  now: string,
): Promise<EntitlementRow[]> {
  const [activeTxs, graceTxs, activeGrants] = await Promise.all([
    ctx.db
      .query("storekit_transactions")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
      .order("desc")
      .take(2),
    ctx.db
      .query("storekit_transactions")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "grace"))
      .order("desc")
      .take(2),
    ctx.db
      .query("entitlement_grants")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
      .collect(),
  ]);
  return [
    ...activeTxs.map(storekitRow),
    ...graceTxs.map(storekitRow),
    ...activeGrants.map((grant) => grantRow(grant, now)),
  ];
}

async function listNonLiveRows(
  ctx: ReaderCtx,
  userId: string,
  now: string,
): Promise<EntitlementRow[]> {
  const [otherTxLists, expiredGrants, revokedGrants] = await Promise.all([
    Promise.all(
      OTHER_STATUSES.map((status) =>
        ctx.db
          .query("storekit_transactions")
          .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", status))
          .order("desc")
          .take(1),
      ),
    ),
    ctx.db
      .query("entitlement_grants")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "expired"))
      .collect(),
    ctx.db
      .query("entitlement_grants")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "revoked"))
      .collect(),
  ]);
  const transactions = otherTxLists.flat();
  const grants = [...expiredGrants, ...revokedGrants];
  return [...transactions.map(storekitRow), ...grants.map((grant) => grantRow(grant, now))];
}

/**
 * The rows of the SQL `user_entitlements` view that can decide `resolveUserEntitlement`, for one user:
 * the newest StoreKit transactions of each status plus the entitlement grants. A renewal is a new
 * transaction, so a long subscriber has many expired ones and this reads a few of them.
 * Within a status the row with the latest end wins, so an older row is never the best one.
 */
export async function listUserEntitlements(
  ctx: ReaderCtx,
  userId: string,
  now: string = nowIso(),
): Promise<EntitlementRow[]> {
  const [live, nonLive] = await Promise.all([
    listLiveGrantingRows(ctx, userId, now),
    listNonLiveRows(ctx, userId, now),
  ]);
  return [...live, ...nonLive];
}

function grantsAccess(row: EntitlementRow, now: string): boolean {
  const end = row.current_period_end;
  if (row.source === "storekit") {
    return (row.status === "active" || row.status === "grace") && end !== null && end > now;
  }
  if (row.source === "lifetime_grant") {
    return row.status === "lifetime" && (end === null || end > now);
  }
  return row.status === "active" && end !== null && end > now;
}

function statusRank(status: string): number {
  switch (status) {
    case "lifetime":
      return 0;
    case "active":
      return 1;
    case "grace":
      return 2;
    default:
      return 3;
  }
}

/** Sort order shared with SQL: `current_period_end desc nulls first`, then `updated_at desc`. */
export function compareByPeriodAndUpdate(
  a: { current_period_end: string | null; updated_at: string | null },
  b: { current_period_end: string | null; updated_at: string | null },
): number {
  if (a.current_period_end !== b.current_period_end) {
    if (a.current_period_end === null) return -1;
    if (b.current_period_end === null) return 1;
    return a.current_period_end < b.current_period_end ? 1 : -1;
  }
  if (a.updated_at === b.updated_at) return 0;
  if (a.updated_at === null) return -1;
  if (b.updated_at === null) return 1;
  return a.updated_at < b.updated_at ? 1 : -1;
}

function sortEntitlementItems(items: { row: EntitlementRow; grants: boolean }[]): void {
  items.sort((a, b) => {
    if (a.grants !== b.grants) return a.grants ? -1 : 1;
    const rank = statusRank(a.row.status) - statusRank(b.row.status);
    if (rank !== 0) return rank;
    return compareByPeriodAndUpdate(a.row, b.row);
  });
}

/**
 * Fast-path access check used by couple authorization gates: reads only statuses that can grant
 * access (`active`, active grants, and `grace` only as fallback) and skips `subscription_products`.
 */
export async function resolveDirectAccess(
  ctx: ReaderCtx,
  userId: string,
  now: string = nowIso(),
): Promise<{ is_entitled: boolean; current_period_end: string | null }> {
  const [activeTxs, activeGrants] = await Promise.all([
    ctx.db
      .query("storekit_transactions")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
      .order("desc")
      .take(2),
    ctx.db
      .query("entitlement_grants")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
      .collect(),
  ]);
  const granting = [
    ...activeTxs.map(storekitRow),
    ...activeGrants.map((grant) => grantRow(grant, now)),
  ].filter((row) => grantsAccess(row, now));
  if (granting.length > 0) {
    granting.sort((a, b) => {
      const rank = statusRank(a.status) - statusRank(b.status);
      if (rank !== 0) return rank;
      return compareByPeriodAndUpdate(a, b);
    });
    return { is_entitled: true, current_period_end: granting[0]!.current_period_end };
  }
  const graceTxs = await ctx.db
    .query("storekit_transactions")
    .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "grace"))
    .order("desc")
    .take(2);
  const grantingGrace = graceTxs.map(storekitRow).filter((row) => grantsAccess(row, now));
  if (grantingGrace.length === 0) {
    return { is_entitled: false, current_period_end: null };
  }
  grantingGrace.sort(compareByPeriodAndUpdate);
  return { is_entitled: true, current_period_end: grantingGrace[0]!.current_period_end };
}

/** Port of `internal.resolve_user_entitlement`. */
export async function resolveUserEntitlement(
  ctx: ReaderCtx,
  userId: string,
  now: string = nowIso(),
): Promise<ResolvedEntitlement> {
  // Most users in a couple are either the non-paying partner (zero StoreKit rows) or hold a
  // lifetime grant (rank 0, beats every StoreKit row). Checking grants + existence of any StoreKit
  // row in 2 parallel queries resolves those cases without querying all 6 StoreKit statuses.
  const [grants, anyTx] = await Promise.all([
    ctx.db
      .query("entitlement_grants")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId))
      .collect(),
    ctx.db
      .query("storekit_transactions")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId))
      .first(),
  ]);

  const rows: { row: EntitlementRow; grants: boolean }[] = grants.map((grant) => {
    const row = grantRow(grant, now);
    return { row, grants: grantsAccess(row, now) };
  });

  // A granting lifetime grant has rank 0 and no end, so no StoreKit row can outrank it.
  const hasLifetimeGrant = rows.some((item) => item.grants && item.row.status === "lifetime");

  if (anyTx !== null && !hasLifetimeGrant) {
    const activeTxs = await ctx.db
      .query("storekit_transactions")
      .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
      .order("desc")
      .take(2);
    for (const tx of activeTxs) {
      const row = storekitRow(tx);
      rows.push({ row, grants: grantsAccess(row, now) });
    }
    // `active` (rank 1) beats `grace` (rank 2) and all non-live statuses (rank 3).
    if (!rows.some((item) => item.grants)) {
      const graceTxs = await ctx.db
        .query("storekit_transactions")
        .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "grace"))
        .order("desc")
        .take(2);
      for (const tx of graceTxs) {
        const row = storekitRow(tx);
        rows.push({ row, grants: grantsAccess(row, now) });
      }
      if (!rows.some((item) => item.grants)) {
        const otherTxLists = await Promise.all(
          OTHER_STATUSES.map((status) =>
            ctx.db
              .query("storekit_transactions")
              .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", status))
              .order("desc")
              .take(1),
          ),
        );
        for (const tx of otherTxLists.flat()) {
          rows.push({ row: storekitRow(tx), grants: false });
        }
      }
    }
  }

  sortEntitlementItems(rows);
  const best = rows[0]?.row;
  const product = best?.product_id ? await getByUuid(ctx, "subscription_products", best.product_id) : null;
  return {
    user_id: userId,
    is_entitled: rows.some((item) => item.grants),
    source: best?.source ?? null,
    status: best?.status ?? null,
    product_id: best?.product_id ?? null,
    billing_period: product?.billing_period ?? null,
    current_period_end: best?.current_period_end ?? null,
    will_renew: best?.will_renew ?? false,
    subscribed_since: best?.subscribed_since ?? null,
    updated_at: best?.updated_at ?? null,
  };
}

/**
 * When access ends for the people these entitlements belong to (a couple, or one person without
 * one), or null when nothing ends it: someone's subscription renews by itself, someone has access
 * with no end, or nobody has access.
 */
export function accessEndsAt(entitlements: ResolvedEntitlement[]): string | null {
  let end: string | null = null;
  for (const entitlement of entitlements) {
    if (!entitlement.is_entitled) continue;
    if (entitlement.will_renew || entitlement.current_period_end === null) return null;
    if (end === null || entitlement.current_period_end > end) end = entitlement.current_period_end;
  }
  return end;
}

/** Port of `internal.user_has_direct_entitlement`. */
export async function userHasDirectEntitlement(ctx: ReaderCtx, userId: string): Promise<boolean> {
  return (await resolveDirectAccess(ctx, userId)).is_entitled;
}

/** Revokes a grant. Returns false when it was already revoked, so a repeated revoke keeps the first reason and time. */
export async function revokeEntitlementGrant(
  ctx: WriterCtx,
  grant: Doc<"entitlement_grants">,
  reason: string,
): Promise<boolean> {
  if (grant.status === "revoked") return false;
  await ctx.db.patch(
    grant._id,
    withUpdatedAt({ status: "revoked" as const, revoked_at: nowIso(), revoked_reason: reason }),
  );
  return true;
}
