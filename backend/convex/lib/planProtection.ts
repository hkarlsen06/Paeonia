import type { ReaderCtx } from "./db";
import { requireSealed } from "./encryption";

// Titles and notes the partners keep for their memories, countdowns, visits, list and call plans.
// The account sends an envelope bound to the field's kind, the row and the operation, and
// the server checks its signature before deduplication. It never trims, counts or reads the text.

export type TextProtection = {
  userId: string;
  coupleId: string;
};

/** The value to store for one couple text: the checked envelope. Plaintext is refused. */
export async function protectedText(
  ctx: ReaderCtx,
  protection: TextProtection,
  value: string,
  binding: { kind: string; object: string; revision: string; maxCodePoints: number },
): Promise<string> {
  await requireSealed(ctx, value, {
    userId: protection.userId, coupleId: protection.coupleId, kind: binding.kind, object: binding.object,
    revision: binding.revision, audience: "s", maxBytes: binding.maxCodePoints * 4,
  });
  return value;
}
