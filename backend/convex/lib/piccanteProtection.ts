import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import { sha256Hex } from "./crypto";
import type { PiccanteSealedHide, PiccanteState } from "./piccante";

// Piccante. Each hider commits to every tile, so the server can settle a
// bite once a phone opens that one tile, without learning where the chili is beforehand.

/** A tile opening and a chili are a 1-byte value and a 16-byte salt. */
export const PICCANTE_OPENING_BYTES = 17;
/** 60 characters of up to 4 bytes, padded with spaces, so a note's length stays private. */
export const PICCANTE_NOTE_BYTES = 240;

const commitment = /^[0-9a-f]{64}$/;
const salt = /^[0-9a-f]{32}$/;

export const piccanteObject = (gameId: string, gameNumber: number) => `${gameId}:${gameNumber}`;

export function piccanteCommitment(gameId: string, gameNumber: number, hider: string, tile: number, chili: boolean, saltHex: string) {
  return sha256Hex(`piccante_tile:${gameId}:${gameNumber}:${hider}:${tile}:${chili ? 1 : 0}:${saltHex}`);
}

/** Every envelope is signed by the hider's current device for this round, tile and operation. */
export async function requireSealedHide(
  ctx: ReaderCtx, input: { userId: string; coupleId: string; gameId: string; gameNumber: number; size: number; operationId: string; hide: PiccanteSealedHide },
) {
  const { hide, userId, coupleId, gameId, gameNumber } = input;
  const cells = input.size * input.size;
  if (hide.revision !== input.operationId || hide.commitments.length !== cells || hide.openings.length !== cells ||
    !hide.commitments.every(value => commitment.test(value)) || new Set(hide.commitments).size !== cells) return refuseEncryption();
  const object = piccanteObject(gameId, gameNumber);
  const expect = (kind: string, value: string, objectId: string, maxBytes: number) => requireSealed(ctx, value, {
    userId, coupleId, kind, object: objectId, revision: input.operationId, audience: "g", maxBytes,
  });
  const exact = async (pending: ReturnType<typeof expect>, bytes: number) => {
    if ((await pending).size !== bytes) refuseEncryption();
  };
  await exact(expect("piccante_chili", hide.chili, object, PICCANTE_OPENING_BYTES), PICCANTE_OPENING_BYTES);
  await exact(expect("piccante_note", hide.note, object, PICCANTE_NOTE_BYTES), PICCANTE_NOTE_BYTES);
  for (const [tile, opening] of hide.openings.entries()) {
    await exact(expect("piccante_tile", opening, `${object}:${tile}`, PICCANTE_OPENING_BYTES), PICCANTE_OPENING_BYTES);
  }
}

export type PiccanteOpening = { user_id: string; chili: boolean; salt: string };

/**
 * Checks one opening per hider for the pending tile against their commitments. Returns whether
 * the tile holds a chili. The server learns that only for the tile that was bitten.
 */
export async function settlePiccanteBite(state: PiccanteState, gameId: string, tile: number, openings: PiccanteOpening[]) {
  if (state.chilis.length !== 2 || openings.length !== 2) return refuseEncryption();
  let chili = false;
  for (const { user_id, sealed: hide } of state.chilis) {
    const opened = openings.filter(o => o.user_id === user_id);
    if (opened.length !== 1 || !salt.test(opened[0].salt)) return refuseEncryption();
    const expected = await piccanteCommitment(gameId, state.game_number, user_id, tile, opened[0].chili, opened[0].salt);
    if (hide.commitments[tile] !== expected) return refuseEncryption();
    chili ||= opened[0].chili;
  }
  return chili;
}
