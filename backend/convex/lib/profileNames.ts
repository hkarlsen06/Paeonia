import type { Doc } from "../_generated/dataModel";
import { findCurrentCouple } from "./access";
import { type ReaderCtx, type WriterCtx, withTouch } from "./db";
import { currentEncryptionEpoch, encryptionRequired, refuseEncryption, requireSealed, sealedHeader } from "./encryption";
import { fail } from "./errors";
import { uuidArg } from "./ids";

/**
 * Names on an encrypted account. Only the owner's devices read `profiles.sealed_display_name` (personal
 * `profile_name`, object user id, revision `name_revision`). The partner reads
 * `shared_display_name` (`shared_profile_name`, revision `<name_revision>:<epoch>`), so a new pair
 * or epoch never reuses a retry slot. `couple_members.partner_nickname` is personal
 * `partner_nickname`, object couple id, revision `nickname_revision`.
 */

/** 80 code points for an account name, 30 for a nickname, at most 4 UTF-8 bytes each. */
const NAME_MAX_BYTES = 320;
const NICKNAME_MAX_BYTES = 120;

export function isEnvelope(value: unknown): value is `p1.${string}` {
  return typeof value === "string" && value.startsWith("p1.");
}

export function sharedNameRevision(nameRevision: string, epochId: string): string {
  return `${nameRevision}:${epochId}`.toLowerCase();
}

/** An encrypted pair, or a partner who protects names, gets no server-readable name. */
export async function namesProtected(ctx: ReaderCtx, ...userIds: (string | null | undefined)[]): Promise<boolean> {
  for (const userId of userIds) {
    if (userId && await encryptionRequired(ctx, userId)) return true;
  }
  return false;
}

/** The owner's sealed name. A plaintext name left from before enrollment never goes back out. */
export function ownSealedName(profile: Doc<"profiles">) {
  return isEnvelope(profile.sealed_display_name) && profile.name_revision
    ? { display_name: profile.sealed_display_name, name_revision: profile.name_revision }
    : { display_name: null, name_revision: null };
}

/** The partner's shared copy, only while it is bound to this couple's current epoch and name. */
export async function sharedNameFor(ctx: ReaderCtx, profile: Doc<"profiles"> | null, coupleId: string) {
  const empty = { name: null, revision: null };
  const value = profile?.shared_display_name;
  if (!profile || !isEnvelope(value) || !profile.name_revision) return empty;
  const epoch = await currentEncryptionEpoch(ctx, coupleId);
  let header: ReturnType<typeof sealedHeader>;
  try {
    header = sealedHeader(value);
  } catch {
    return empty;
  }
  if (!epoch?.accepted_by || header.audience !== "s" || header.kind !== "shared_profile_name" ||
    header.author !== profile.user_id || header.object !== profile.user_id || header.couple !== coupleId ||
    header.epoch !== epoch.id || header.revision !== sharedNameRevision(profile.name_revision, epoch.id)) {
    return empty;
  }
  return { name: value, revision: profile.name_revision };
}

async function requireShared(ctx: ReaderCtx, userId: string, value: string, nameRevision: string) {
  const couple = await findCurrentCouple(ctx, userId);
  const epoch = couple ? await currentEncryptionEpoch(ctx, couple.id) : null;
  if (!couple || !epoch) return refuseEncryption();
  await requireSealed(ctx, value, {
    userId, coupleId: couple.id, kind: "shared_profile_name", object: userId,
    revision: sharedNameRevision(nameRevision, epoch.id), audience: "s", maxBytes: NAME_MAX_BYTES,
  });
}

/**
 * The fields an encrypted owner writes for a new name. Plaintext, a missing revision or a copy for
 * another couple or epoch is refused. Without a shared copy the old one goes, so the partner never
 * sees a name the owner replaced.
 */
export async function sealedNamePatch(
  ctx: ReaderCtx,
  userId: string,
  input: { name: unknown; revision: unknown; shared?: unknown },
) {
  if (!isEnvelope(input.name)) return refuseEncryption();
  const revision = uuidArg(input.revision);
  await requireSealed(ctx, input.name, {
    userId, coupleId: null, kind: "profile_name", object: userId, revision, audience: "p", maxBytes: NAME_MAX_BYTES,
  });
  let shared: string | undefined;
  if (input.shared !== undefined && input.shared !== null) {
    if (!isEnvelope(input.shared)) return refuseEncryption();
    await requireShared(ctx, userId, input.shared, revision);
    shared = input.shared;
  }
  return { display_name: undefined, sealed_display_name: input.name, name_revision: revision, shared_display_name: shared };
}

/** Adds the partner copy of the owner's current name for the current couple and epoch. */
export async function shareProfileName(
  ctx: WriterCtx,
  profile: Doc<"profiles">,
  input: { revision: unknown; shared: unknown },
) {
  const revision = uuidArg(input.revision);
  if (!isEnvelope(profile.sealed_display_name) || profile.name_revision !== revision) {
    return fail("40001", "profile name changed");
  }
  if (!isEnvelope(input.shared)) return refuseEncryption();
  await requireShared(ctx, profile.user_id, input.shared, revision);
  if (profile.shared_display_name !== input.shared) {
    await ctx.db.patch(profile._id, withTouch(profile, { shared_display_name: input.shared }));
  }
}

/**
 * Allows a device to replace a name it verified it can no longer open, and only the exact revision it
 * checked. The proof is the account history alone: the name's archive was superseded, and a later
 * replacement up to the current one started over or came from partner approval. An ordinary
 * rotation carries the older archive forward, so a name sealed before one is never replaced here.
 */
export async function requireLostName(ctx: ReaderCtx, profile: Doc<"profiles">, replaces: unknown) {
  const revision = uuidArg(replaces);
  if (!isEnvelope(profile.sealed_display_name) || profile.name_revision !== revision) {
    return fail("40001", "profile name changed");
  }
  const { archive } = sealedHeader(profile.sealed_display_name);
  const records = await ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", (q) => q.eq("user_id", profile.user_id)).collect();
  const source = records.find((row) => row.archive_id === archive);
  const current = records.find((row) => !row.superseded_at);
  if (!source?.superseded_at || !current || !records.some((row) =>
    row.generation > source.generation && row.generation <= current.generation &&
    (row.installation?.kind === "abandon" || row.installation?.kind === "released"))) {
    return fail("23514", "profile name is still readable");
  }
}

/** The caller's nickname for their partner, sealed for the caller alone. */
export async function sealedNickname(
  ctx: ReaderCtx,
  userId: string,
  coupleId: string,
  input: { nickname: unknown; revision: unknown },
) {
  if (input.nickname === null) return { partner_nickname: undefined, nickname_revision: undefined };
  if (!isEnvelope(input.nickname)) return refuseEncryption();
  const revision = uuidArg(input.revision);
  await requireSealed(ctx, input.nickname, {
    userId, coupleId: null, kind: "partner_nickname", object: coupleId, revision,
    audience: "p", maxBytes: NICKNAME_MAX_BYTES,
  });
  return { partner_nickname: input.nickname, nickname_revision: revision };
}

/** A copy shared with an ended couple's key is useless to anyone else, so it goes with the couple. */
export async function clearSharedProfileNames(ctx: WriterCtx, coupleId: string, userIds: string[]) {
  for (const userId of userIds) {
    const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique();
    if (!isEnvelope(profile?.shared_display_name)) continue;
    let couple: string | null = null;
    try {
      couple = sealedHeader(profile.shared_display_name).couple;
    } catch {
      couple = coupleId;
    }
    if (couple === coupleId) await ctx.db.patch(profile._id, withTouch(profile, { shared_display_name: undefined }));
  }
}
