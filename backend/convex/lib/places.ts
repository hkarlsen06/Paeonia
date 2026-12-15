import { v, type Infer } from "convex/values";
import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import { fail } from "./errors";
import { btrimToNull, charLength } from "./text";

// A place a partner picked on the map for a memory or a visit. City and country are stored with it
// so the memories map can count places without looking addresses up.

const optString = v.optional(v.string());

/** The stored shape, shared by `memories.place` and `visits.place`. */
export const placeField = v.object({
  name: v.string(),
  latitude: v.number(),
  longitude: v.number(),
  city: optString,
  country_code: optString,
});

export type Place = Infer<typeof placeField>;

/** The argument the app sends. Null or a missing key means "no place". An encrypted account sends a sealed string. */
export const placeArg = v.optional(
  v.union(
    v.null(),
    v.string(),
    v.object({
      name: v.string(),
      latitude: v.number(),
      longitude: v.number(),
      city: v.optional(v.union(v.null(), v.string())),
      country_code: v.optional(v.union(v.null(), v.string())),
    }),
  ),
);

/**
 * Checks a place sent by the app and trims its text. Null means "no place". The name is required,
 * the coordinates must be on the globe, and the country is an ISO 3166 two-letter code. `owner`
 * names the row in the error, such as "memory".
 */
export function normalizePlace(place: Infer<typeof placeArg>, owner: string): Place | null {
  if (place === null || place === undefined) return null;
  if (typeof place === "string") return refuseEncryption();
  const name = btrimToNull(place.name);
  if (name === null) return fail("23514", `${owner} place name is required`);
  if (charLength(name) > 160) return fail("23514", `${owner} place name is too long`);
  const { latitude, longitude } = place;
  if (!Number.isFinite(latitude) || latitude < -90 || latitude > 90) {
    return fail("23514", `${owner} place latitude is out of range`);
  }
  if (!Number.isFinite(longitude) || longitude < -180 || longitude > 180) {
    return fail("23514", `${owner} place longitude is out of range`);
  }
  const city = btrimToNull(place.city);
  if (city !== null && charLength(city) > 120) return fail("23514", `${owner} place city is too long`);
  const countryCode = btrimToNull(place.country_code);
  if (countryCode !== null && !/^[A-Z]{2}$/.test(countryCode)) {
    return fail("23514", `${owner} place country code is not valid`);
  }
  return {
    name,
    latitude,
    longitude,
    ...(city === null ? {} : { city }),
    ...(countryCode === null ? {} : { country_code: countryCode }),
  };
}

/** A sealed place holds the JSON of `Place`: name, coordinates, city and country. */
const SEALED_PLACE_MAX_BYTES = 1_024;

/** How a row stores its place. An encrypted account's place is one envelope with its revision, and never coordinates. */
export type StoredPlace =
  | { place: Place; sealed_place?: undefined; place_revision?: undefined }
  | { place?: undefined; sealed_place: string; place_revision: string };

/** The fields that clear a row's place, plaintext or sealed. */
export const NO_PLACE = { place: undefined, sealed_place: undefined, place_revision: undefined } as const;

/**
 * Checks a place before deduplication. An encrypted account must send an envelope signed for
 * `kind`, `object` and `revision`, and anyone else a plaintext place. Null means "no place".
 */
export async function protectedPlace(
  ctx: ReaderCtx,
  place: Infer<typeof placeArg>,
  expected: { encrypted: boolean; owner: string; userId: string; coupleId: string; kind: string; object: string; revision: string },
): Promise<StoredPlace | null> {
  if (place === null || place === undefined) return null;
  if (!expected.encrypted) {
    const plain = normalizePlace(place, expected.owner);
    return plain && { place: plain };
  }
  if (typeof place !== "string") return refuseEncryption();
  await requireSealed(ctx, place, {
    userId: expected.userId, coupleId: expected.coupleId, kind: expected.kind, object: expected.object,
    revision: expected.revision, audience: "s", maxBytes: SEALED_PLACE_MAX_BYTES,
  });
  return { sealed_place: place, place_revision: expected.revision.toLowerCase() };
}

/** What a reader gets: the plaintext place, or the envelope with what it was sealed for. */
export function placeView(row: { place?: Place; sealed_place?: string; place_revision?: string }) {
  return {
    place: row.place ?? null,
    ...(row.sealed_place !== undefined && { sealed_place: row.sealed_place, place_revision: row.place_revision ?? null }),
  };
}
