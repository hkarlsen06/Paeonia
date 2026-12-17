import { v, type Infer } from "convex/values";
import type { ReaderCtx } from "./db";
import { requireSealed } from "./encryption";

// A place a partner picked on the map for a memory or a visit. The phone seals it as one envelope, so
// the server never sees a name or coordinates.

/** The argument the app sends. Null or a missing key means "no place"; a place is a sealed string. */
export const placeArg = v.optional(v.union(v.null(), v.string()));

/** A sealed place holds the JSON of a place: name, coordinates, city and country. */
const SEALED_PLACE_MAX_BYTES = 1_024;

/** How a row stores its place: one envelope with its revision, and never coordinates. */
export type StoredPlace = { sealed_place: string; place_revision: string };

/** The fields that clear a row's place. */
export const NO_PLACE = { sealed_place: undefined, place_revision: undefined } as const;

/** Checks a place before deduplication. The phone must send an envelope signed for `kind`, `object` and `revision`. Null means "no place". */
export async function protectedPlace(
  ctx: ReaderCtx,
  place: Infer<typeof placeArg>,
  expected: { userId: string; coupleId: string; kind: string; object: string; revision: string },
): Promise<StoredPlace | null> {
  if (place === null || place === undefined) return null;
  await requireSealed(ctx, place, {
    userId: expected.userId, coupleId: expected.coupleId, kind: expected.kind, object: expected.object,
    revision: expected.revision, audience: "s", maxBytes: SEALED_PLACE_MAX_BYTES,
  });
  return { sealed_place: place, place_revision: expected.revision.toLowerCase() };
}

/** What a reader gets: the envelope with what it was sealed for. `place` stays null on the wire. */
export function placeView(row: { sealed_place?: string; place_revision?: string }) {
  return {
    place: null,
    ...(row.sealed_place !== undefined && { sealed_place: row.sealed_place, place_revision: row.place_revision ?? null }),
  };
}
