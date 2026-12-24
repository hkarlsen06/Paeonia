import type { Doc } from "../_generated/dataModel";
import { findCurrentCouple } from "./access";
import { getByUuid, withTouch, type ReaderCtx, type WriterCtx } from "./db";
import { fail } from "./errors";
import { queueOldMediaAssetIfOrphaned } from "./mediaOrphans";
import { enqueueLockScreenRefreshForPartner, LOCK_SCREEN_REFRESH_DELAY_SECONDS } from "./notifications";
import { refreshStreakAfterProfileTimeZoneChange } from "./streaks";
import { isUsableMediaAsset } from "./mediaAssetState";
import { requireMediaProtection } from "./mediaEncryption";
import { ownSealedName } from "./profileNames";

type ProfileColumns = Omit<Doc<"profiles">, "_id" | "_creationTime" | "user_id" | "revision" | "created_at" | "updated_at">;

/** Convex's `patch` removes a field set to `undefined`, so such a key clears the column. */
export type ProfilePatch = Partial<ProfileColumns>;

const PHOTO_COLUMNS = [
  "profile_photo_asset_id",
  "provider_profile_photo_asset_id",
  "provider_profile_photo_source",
  "deleted_at",
] as const;

/**
 * Every column account deletion clears. It writes the moderation columns and `deleted_at` itself. A new
 * column fails the typecheck until it is listed here or kept below. Reading the columns from `schema.ts`
 * instead would load the whole schema on every call of each function that uses a profile.
 */
const CLEARED_BY_ACCOUNT_DELETION: Record<
  Exclude<
    keyof ProfileColumns,
    "deleted_at" | "moderation_status" | "moderated_at" | "moderated_by" | "moderation_report_id"
  >,
  undefined
> = {
  sealed_display_name: undefined,
  battery_choice_at: undefined,
  name_revision: undefined,
  shared_display_name: undefined,
  avatar_decoration: undefined,
  profile_photo_asset_id: undefined,
  time_zone_id: undefined,
  time_zone_updated_at: undefined,
  onboarding_completed_at: undefined,
  provider_profile_photo_asset_id: undefined,
  provider_profile_photo_source: undefined,
  shares_usage: undefined,
  shares_usage_decided_at: undefined,
  shares_usage_notice: undefined,
  shows_presence: undefined,
  shares_battery: undefined,
  private_topics_consent_at: undefined,
  private_topics_consent_notice: undefined,
};

export function clearedForAccountDeletion(): ProfilePatch {
  return { ...CLEARED_BY_ACCOUNT_DELETION };
}

function profileRow(profile: Doc<"profiles">) {
  return {
    user_id: profile.user_id,
    profile_photo_asset_id: profile.profile_photo_asset_id ?? null,
    time_zone_id: profile.time_zone_id ?? null,
    time_zone_updated_at: profile.time_zone_updated_at ?? null,
    onboarding_completed_at: profile.onboarding_completed_at ?? null,
    revision: profile.revision,
    moderation_status: profile.moderation_status,
    created_at: profile.created_at,
    updated_at: profile.updated_at,
    deleted_at: profile.deleted_at ?? null,
    provider_profile_photo_asset_id: profile.provider_profile_photo_asset_id ?? null,
    provider_profile_photo_source: profile.provider_profile_photo_source ?? null,
  };
}

function profileSummaryRow(profile: Doc<"profiles">) {
  return {
    user_id: profile.user_id,
    time_zone_id: profile.time_zone_id ?? null,
    time_zone_updated_at: profile.time_zone_updated_at ?? null,
    onboarding_completed_at: profile.onboarding_completed_at ?? null,
    profile_photo_asset_id: profile.profile_photo_asset_id ?? null,
    provider_profile_photo_asset_id: profile.provider_profile_photo_asset_id ?? null,
    provider_profile_photo_source: profile.provider_profile_photo_source ?? null,
  };
}

export async function ownProfileRow(_ctx: ReaderCtx, profile: Doc<"profiles">) {
  return { ...profileRow(profile), ...ownSealedName(profile) };
}

export async function ownProfileSummaryRow(_ctx: ReaderCtx, profile: Doc<"profiles">) {
  return { ...profileSummaryRow(profile), ...ownSealedName(profile) };
}

export async function findProfile(ctx: ReaderCtx, userId: string): Promise<Doc<"profiles"> | null> {
  return await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
}

async function assertProfilePhotoAssetOwner(
  ctx: WriterCtx,
  previous: Doc<"profiles">,
  next: Doc<"profiles">,
): Promise<{ clear: boolean }> {
  if (next.deleted_at !== undefined) {
    return { clear: true };
  }
  if ((next.provider_profile_photo_asset_id === undefined) !== (next.provider_profile_photo_source === undefined)) {
    fail("23514", "provider profile photo asset and source must be set together");
  }
  if (next.provider_profile_photo_source !== undefined && next.provider_profile_photo_source !== "google") {
    fail("23514", "provider profile photo source is not supported");
  }
  for (const column of ["profile_photo_asset_id", "provider_profile_photo_asset_id"] as const) {
    const assetId = next[column];
    if (assetId === undefined) {
      continue;
    }
    const asset = await getByUuid(ctx, "media_assets", assetId);
    if (!asset) {
      fail("23503", "profile photo asset was not found");
    }
    if (
      asset.owner_user_id !== next.user_id ||
      asset.bucket !== "profile-photos" ||
      asset.media_type !== "image" ||
      !isUsableMediaAsset(asset)
    ) {
      fail("23514", "profile photo asset is not usable");
    }
    if (assetId !== previous[column]) await requireMediaProtection(ctx, next.user_id, asset);
  }
  return { clear: false };
}

export async function updateProfile(
  ctx: WriterCtx,
  profile: Doc<"profiles">,
  patch: ProfilePatch,
): Promise<Doc<"profiles">> {
  let effective: ProfilePatch = patch;
  const photoRelated = PHOTO_COLUMNS.some((column) => column in patch);
  if (photoRelated) {
    const { clear } = await assertProfilePhotoAssetOwner(ctx, profile, { ...profile, ...patch });
    if (clear) {
      effective = {
        ...patch,
        profile_photo_asset_id: undefined,
        provider_profile_photo_asset_id: undefined,
        provider_profile_photo_source: undefined,
      };
    }
  }
  await ctx.db.patch(profile._id, withTouch(profile, effective));
  const updated = (await ctx.db.get(profile._id))!;

  if (photoRelated) {
    const deletedNow = profile.deleted_at === undefined && updated.deleted_at !== undefined;
    const oldIds: string[] = [];
    if (
      profile.profile_photo_asset_id !== undefined &&
      (profile.profile_photo_asset_id !== updated.profile_photo_asset_id || deletedNow)
    ) {
      oldIds.push(profile.profile_photo_asset_id);
    }
    if (
      profile.provider_profile_photo_asset_id !== undefined &&
      (profile.provider_profile_photo_asset_id !== updated.provider_profile_photo_asset_id || deletedNow)
    ) {
      oldIds.push(profile.provider_profile_photo_asset_id);
    }
    await queueOldMediaAssetIfOrphaned(ctx, ...oldIds);
  }
  await refreshStreakAfterProfileTimeZoneChange(ctx, updated.user_id, profile.time_zone_id, updated.time_zone_id);
  if (profile.time_zone_id !== updated.time_zone_id) {
    const couple = await findCurrentCouple(ctx, updated.user_id);
    if (couple) {
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: couple.id,
        actor_user_id: updated.user_id,
        delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
      });
    }
  }
  return updated;
}
