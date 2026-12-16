import { hmacSha256Hex, sha256Hex } from "./crypto";
import type { ReaderCtx } from "./db";
import { fail, uniqueViolation } from "./errors";
import { newUuid } from "./ids";

/** The app's invite code alphabet: digits and capitals without I, L, O and U. */
export const INVITE_CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/** Six characters from the app's invite code alphabet. App Review codes have the same shape. */
export const INVITE_CODE_PATTERN = /^[0-9ABCDEFGHJKMNPQRSTVWXYZ]{6}$/;

/**
 * Port of `internal.hash_pairing_invite_code`: HMAC-SHA256 of the six-character
 * code with the `INVITE_CODE_PEPPER` environment variable, as lowercase hex.
 */
export async function hashPairingInviteCode(code: string | null | undefined): Promise<string> {
  if (code === null || code === undefined || !INVITE_CODE_PATTERN.test(code)) {
    return fail("23514", "invalid invite code");
  }
  return await hmacSha256Hex(inviteCodePepper(), code);
}

function inviteCodePepper(): string {
  const pepper = process.env.INVITE_CODE_PEPPER;
  if (!pepper) {
    return fail("22023", "invite code pepper is not configured");
  }
  return pepper;
}

/**
 * The code for an invite: 30 bits of an HMAC of the invite id with the pepper, five bits per
 * character. The server picks the code so that nobody can learn which codes exist by asking for
 * one, and a replay rebuilds the same code from the stored invite id, so no table holds the code.
 */
export async function pairingInviteCodeFor(inviteId: string): Promise<string> {
  const bits = parseInt((await hmacSha256Hex(inviteCodePepper(), `pairing-invite-code:${inviteId}`)).slice(0, 8), 16);
  let code = "";
  for (let index = 0; index < 6; index += 1) {
    code += INVITE_CODE_ALPHABET[(bits >>> (5 * index)) & 31];
  }
  return code;
}

export function hashReviewAccessCode(code: string): Promise<string> {
  return sha256Hex(code);
}

export function locatorByHash(ctx: ReaderCtx, hash: string) {
  return ctx.db.query("typed_invite_locators").withIndex("by_code_hash", q => q.eq("code_hash", hash)).unique();
}

/** Reserve one six-character namespace across invitations, device locators and review codes. */
export async function unusedInviteId(ctx: ReaderCtx) {
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const id = newUuid();
    const code = await pairingInviteCodeFor(id);
    const codeHash = await hashPairingInviteCode(code);
    const reviewHash = await hashReviewAccessCode(code);
    const [invite, locator, review] = await Promise.all([
      ctx.db.query("pairing_invite_secrets").withIndex("by_code_hash", q => q.eq("code_hash", codeHash)).first(),
      locatorByHash(ctx, codeHash),
      ctx.db.query("review_access_codes").withIndex("by_code_hash", q => q.eq("code_hash", reviewHash)).first(),
    ]);
    if (!invite && !locator && !review) return { id, codeHash };
  }
  return uniqueViolation("pairing_invite_secrets_code_hash_unique");
}
