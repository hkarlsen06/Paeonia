import { EDIT_TAG_SLOTS, matchKey, normalizeWord, SEALED_WORD_BYTES, stemKey, type WordTags } from "./lib/mindMeld";
import { MAX_SPOT, SEALED_TOPIC_BYTES } from "./lib/consensio";

// A second, independent writer of what the phone sends for Mind Meld and Consensio
// (ios/PaeoniaShared/Encryption/WordGameProtection*.swift). The real phone derives the MAC key from
// the couple's verified epoch key. Here both partners of a test couple share a random one.

const utf8 = new TextEncoder();
const toHex = (buffer: ArrayBuffer) => Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");

/** One couple's `authenticationCode(data, domain)`. */
export function coupleMac() {
  const secret = crypto.getRandomValues(new Uint8Array(32));
  return async (data: string, domain: string): Promise<string> => {
    const info = utf8.encode(`paeonia.mac.1.${domain}`);
    const keyBytes = new Uint8Array(await crypto.subtle.digest("SHA-256", new Uint8Array([...secret, ...info])));
    const key = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return toHex(await crypto.subtle.sign("HMAC", key, utf8.encode(data)));
  };
}
export type CoupleMac = ReturnType<typeof coupleMac>;

/** The tags the phone sends with a word. */
export async function wordTagsFor(mac: CoupleMac, roundId: string, userId: string, word: string): Promise<WordTags> {
  const key = matchKey(normalizeWord(word));
  const tag = async (data: string, name: string) => (await mac(data, `mind_meld.${roundId.toLowerCase()}.${name}`)).slice(0, 32);
  const pad = (slot: string) => tag(`${userId.toLowerCase()}:${slot}`, "pad");
  const letters = Array.from(key);
  const editable = letters.length >= 5 && letters.length <= EDIT_TAG_SLOTS;
  const without = (i: number) => [...letters.slice(0, i), ...letters.slice(i + 1)].join("");
  const substitute = editable ? await Promise.all(letters.map((_, i) => tag(`${i}:${without(i)}`, "substitute"))) : [];
  const deletions = editable ? [...new Set(letters.map((_, i) => without(i)))] : [];
  const remove = await Promise.all(deletions.map((item) => tag(item, "edit")));
  const fill = async (list: string[], name: string) => {
    for (let slot = list.length; slot < EDIT_TAG_SLOTS; slot += 1) list.push(await pad(`${name}:${slot}`));
    return list.sort();
  };
  return {
    exact: await tag(key, "exact"),
    stem: await tag(stemKey(key), "stem"),
    edit: editable ? await tag(key, "edit") : await pad("edit"),
    substitute: await fill(substitute, "substitute"),
    delete: await fill(remove, "delete"),
  };
}

export function paddedWord(word: string): string {
  const text = normalizeWord(word);
  return text + " ".repeat(SEALED_WORD_BYTES - utf8.encode(text).length);
}

export function paddedTopic(topic: { topic_id?: string; language?: string; subject: string; left_end: string; right_end: string }): string {
  const json = JSON.stringify(Object.fromEntries(Object.entries(topic).sort(([a], [b]) => (a < b ? -1 : 1))));
  return json + " ".repeat(SEALED_TOPIC_BYTES - utf8.encode(json).length);
}

export const digits = (value: number) => String(value).padStart(3, "0");

const spotDomain = (roundId: string) => `consensio.${roundId.toLowerCase()}.spot`;

/** The 64 hex key of one guess. */
export function guessKey(mac: CoupleMac, roundId: string, guess: number): Promise<string> {
  return mac(digits(guess), spotDomain(roundId));
}

/** Every guess's tag and masked distance, sorted by tag. */
export async function spotTable(mac: CoupleMac, roundId: string, spot: number): Promise<string[]> {
  const entries: string[] = [];
  for (let guess = 0; guess <= MAX_SPOT; guess += 1) {
    const key = await guessKey(mac, roundId, guess);
    const masked = Math.abs(guess - spot) ^ parseInt(key.slice(32, 34), 16);
    entries.push(key.slice(0, 32) + masked.toString(16).padStart(2, "0"));
  }
  return entries.sort();
}
