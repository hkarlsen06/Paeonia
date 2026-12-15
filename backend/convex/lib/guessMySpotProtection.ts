import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import { fail } from "./errors";

// Guess my spot for encrypted couples. The sender seals the spot, place and date; the server
// releases that envelope to the guesser only after their sealed guess is stored. A phone that
// opened both reports the distance, and the server scores it.

/** The spot, place name, city, country and date as padded JSON, so their length stays private. */
export const GUESS_SPOT_BYTES = 1_024;
/** A guess as padded JSON. */
export const GUESS_PIN_BYTES = 64;
/** Half of the earth's circumference on the scoring sphere, rounded up. */
export const MAX_DISTANCE_M = 20_015_116;

async function exactly(ctx: ReaderCtx, value: string, expected: Parameters<typeof requireSealed>[2]) {
  const header = await requireSealed(ctx, value, expected);
  if (header.size !== expected.maxBytes) refuseEncryption();
}

export function requireSealedSpot(ctx: ReaderCtx, value: string, input: { userId: string; coupleId: string; roundId: string; operationId: string }) {
  return exactly(ctx, value, { userId: input.userId, coupleId: input.coupleId, kind: "guess_spot", object: input.roundId,
    revision: input.operationId, audience: "g", maxBytes: GUESS_SPOT_BYTES });
}

export function requireSealedGuess(ctx: ReaderCtx, value: string, input: { userId: string; coupleId: string; roundId: string; operationId: string }) {
  return exactly(ctx, value, { userId: input.userId, coupleId: input.coupleId, kind: "guess_spot_guess", object: input.roundId,
    revision: input.operationId, audience: "s", maxBytes: GUESS_PIN_BYTES });
}

/** A whole number of metres no further than the far side of the earth. */
export function distanceArg(value: number): number {
  if (!Number.isInteger(value) || value < 0 || value > MAX_DISTANCE_M) return fail("23514", "distance must be whole metres from 0 to 20015116");
  return value;
}
