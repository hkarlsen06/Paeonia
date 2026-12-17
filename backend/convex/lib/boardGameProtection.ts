import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed, sealedHeader } from "./encryption";
import { uuidArg } from "./ids";

// Stakes and marks arrive sealed by the phone. The server checks the seal's
// author, couple, epoch, binding and size and stores the ciphertext untouched.

/** 60 characters of up to four UTF-8 bytes each. */
const MAX_STAKE_BYTES = 240;
/** The limit of a mark, in raw PKDrawing bytes. */
export const MAX_MARK_BYTES = 48 * 1024;

/** The binding object of a stake: one game number of one game row. */
export function stakeObject(gameId: string, gameNumber: number): string {
  return `${gameId}:${gameNumber}`;
}

function looksSealed(value: string | null): boolean {
  return value !== null && value.trimStart().startsWith("p1.");
}

/**
 * Verifies a sealed stake against the request alone, so a replay verifies the same way after the
 * game has moved on. The caller checks inside the operation that `gameNumber` is the current game.
 */
export async function requireSealedStake(
  ctx: ReaderCtx,
  scope: { userId: string; coupleId: string; gameId: string; gameNumber: number | undefined; revision: string },
  stake: string,
): Promise<void> {
  const { gameNumber } = scope;
  if (gameNumber === undefined || !Number.isSafeInteger(gameNumber) || gameNumber < 1) return refuseEncryption();
  const { size } = await requireSealed(ctx, stake, {
    userId: scope.userId,
    coupleId: scope.coupleId,
    kind: "board_stake",
    object: stakeObject(scope.gameId, gameNumber),
    revision: scope.revision,
    audience: "s",
    maxBytes: MAX_STAKE_BYTES,
  });
  if (size < 1) return refuseEncryption();
}

/**
 * Verifies a sealed mark. Before the partner joins it is personal (no couple), afterwards shared
 * with the couple. Returns the revision to store.
 */
export async function requireSealedMark(
  ctx: ReaderCtx,
  scope: { userId: string; coupleId: string; hasPartner: boolean; revision: string | undefined },
  drawing: string,
): Promise<string> {
  if (scope.revision === undefined) return refuseEncryption();
  const revision = uuidArg(scope.revision);
  const { size } = await requireSealed(ctx, drawing, {
    userId: scope.userId,
    coupleId: scope.hasPartner ? scope.coupleId : null,
    kind: "board_mark",
    object: scope.userId,
    revision,
    audience: scope.hasPartner ? "s" : "p",
    maxBytes: MAX_MARK_BYTES,
  });
  if (size < 1) return refuseEncryption();
  return revision;
}

/** A personal mark is for its owner only, so the partner sees none until it is saved again as shared. */
export function markVisibleToPartner(drawing: string): boolean {
  return looksSealed(drawing) && sealedHeader(drawing).audience === "s";
}
