import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";

// Titles and notes the partners keep for their memories, countdowns, visits, list and call plans.
// An encrypted account sends an envelope bound to the field's kind, the row and the operation, and
// the server checks its signature before deduplication. It never trims, counts or reads the text.

export type TextProtection = {
  encrypted: boolean;
  userId: string;
  coupleId: string;
};

/**
 * The value to store for one couple text: the checked envelope for an encrypted account, or the
 * plaintext normalized by `plain` for a legacy one. An envelope from a legacy account is refused.
 */
export async function protectedText(
  ctx: ReaderCtx,
  protection: TextProtection,
  value: string,
  binding: { kind: string; object: string; revision: string; maxCodePoints: number },
  plain: (value: string) => string,
): Promise<string> {
  if (!protection.encrypted) {
    if (value.trimStart().startsWith("p1.")) return refuseEncryption();
    return plain(value);
  }
  await requireSealed(ctx, value, {
    userId: protection.userId, coupleId: protection.coupleId, kind: binding.kind, object: binding.object,
    revision: binding.revision, audience: "s", maxBytes: binding.maxCodePoints * 4,
  });
  return value;
}
