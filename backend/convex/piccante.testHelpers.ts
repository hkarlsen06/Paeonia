import type { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";

type Member = Awaited<ReturnType<typeof encryptedPair>>["alice"];

const hex = (bytes: Uint8Array) => Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");

/** The hide the phone sends, written apart from the Swift and server code: a commitment and a gated opening for every tile, the chili's tile and the note, all sealed. */
export async function sealedHide(member: Member, gameId: string, gameNumber: number, size: number, chili: number, operation: string, note = "") {
  const salts = Array.from({ length: size * size }, () => hex(crypto.getRandomValues(new Uint8Array(16))));
  const object = `${gameId}:${gameNumber}`;
  // The server only reads envelope sizes, so the fixture's 17 plaintext bytes are ASCII.
  const opening = (tile: number) => `${tile === chili ? 1 : 0}${salts[tile].slice(0, 16)}`;
  const commitments = await Promise.all(salts.map((salt, tile) =>
    sha256Hex(`piccante_tile:${gameId}:${gameNumber}:${member.userId}:${tile}:${tile === chili ? 1 : 0}:${salt}`)));
  const openings = await Promise.all(salts.map((_, tile) => member.seal("piccante_tile", `${object}:${tile}`, operation, opening(tile), "g")));
  return {
    salts,
    hide: {
      revision: operation, commitments, openings,
      chili: await member.seal("piccante_chili", object, operation, `${String.fromCharCode(65 + chili)}${"s".repeat(16)}`, "g"),
      note: await member.seal("piccante_note", object, operation, note.padEnd(240, " "), "g"),
    },
  };
}
