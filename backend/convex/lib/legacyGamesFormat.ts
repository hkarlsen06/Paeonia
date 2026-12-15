import { validateOwnTopic } from "./consensio";
import { sha256Hex } from "./crypto";
import { charLength } from "./text";
import { validateWord } from "./mindMeld";

// Each function returns the exact plaintext the production Swift decoder accepts, or null when
// the legacy value has no faithful representation. Nothing here coerces a value into another one.

const encoder = new TextEncoder();
/** Characters Foundation and JavaScript disagree on as whitespace. A value holding one stays legacy. */
const AMBIGUOUS = /[\u0085\u180e\u200b\ufeff]/u;
const HIDDEN = /[\p{Cc}\p{Co}\p{Cn}]/u;

export function utf8Length(value: string): number {
  return encoder.encode(value).length;
}

/** Right-pads with ASCII spaces to exactly `bytes` UTF-8 bytes. */
export function padded(value: string, bytes: number): string | null {
  const length = utf8Length(value);
  return length > bytes ? null : value + " ".repeat(bytes - length);
}

/** `trimmingCharacters(in: .whitespacesAndNewlines)` for values without ambiguous characters. */
function trimmed(raw: string): string | null {
  if (AMBIGUOUS.test(raw)) return null;
  return raw.trim();
}

/** `components(separatedBy: .whitespacesAndNewlines)` joined by one space. */
function collapsed(raw: string): string | null {
  if (AMBIGUOUS.test(raw)) return null;
  return raw.trim().replace(/\s+/g, " ");
}

/** BoardProtection.validStake. */
export function stakeText(raw: string): string | null {
  const text = trimmed(raw);
  if (!text || charLength(text) > 60 || /[\n\r\u0085\u2028\u2029]/u.test(text)) return null;
  return text;
}

/** DrawGuessProtection.answer, padded to `sealedTextBytes`. */
export function drawAnswer(raw: string): string | null {
  const text = collapsed(raw.normalize("NFC"));
  if (text === null) return null;
  const answer = text.toLowerCase();
  // Graphemes never outnumber code points, so this never accepts a word the phone refuses.
  if (answer !== answer.toLowerCase() || answer !== answer.normalize("NFC") || charLength(answer) < 1 ||
      charLength(answer) > 40) return null;
  return padded(answer, 160);
}

/** WordGameProtection's Mind Meld word: normalized, valid, padded to 128 bytes. */
export function mindMeldWord(raw: string): string | null {
  const word = collapsed(raw);
  if (word === null || validateWord(word) !== null) return null;
  return padded(word, 128);
}

export type LegacyTopic = {
  subject?: string; left_end?: string; right_end?: string; topic_id?: string; language?: string;
};

/** The sorted-key topic JSON of WordGameProtection.placeSpot, padded to 768 bytes. */
export function consensioTopic(row: LegacyTopic): string | null {
  const [subject, left, right] = [row.subject, row.left_end, row.right_end].map((text) => text === undefined ? null : collapsed(text));
  if (!subject || !left || !right || validateOwnTopic(subject, left, right) !== null ||
      (row.topic_id === undefined) !== (row.language === undefined) || row.topic_id === "") return null;
  const topic = row.topic_id === undefined
    ? { left_end: left, right_end: right, subject }
    : { language: row.language, left_end: left, right_end: right, subject, topic_id: row.topic_id };
  return padded(JSON.stringify(topic), 768);
}

/** Three zero-padded digits from "000" to "100". */
export function spotDigits(value: number | undefined): string | null {
  if (value === undefined || !Number.isInteger(value) || value < 0 || value > 100) return null;
  return String(value).padStart(3, "0");
}

function degrees(value: number | undefined, limit: number): number | null {
  if (value === undefined || !Number.isFinite(value) || Math.abs(value) > limit) return null;
  return Math.round(value * 1e6) / 1e6 || 0;
}

function place(raw: string | undefined, max: number): string | null | undefined {
  if (raw === undefined) return null;
  const name = collapsed(raw);
  if (name === null) return undefined;
  if (name === "") return null;
  return charLength(name) > max || HIDDEN.test(name) ? undefined : name;
}

export type LegacySpot = {
  spot_latitude?: number; spot_longitude?: number; place_name?: string; place_city?: string;
  place_country_code?: string; taken_on?: string;
};

/** SecretGameProtection's spot JSON, sorted keys with nulls, padded to 1024 bytes. */
export function guessSpot(row: LegacySpot): string | null {
  const latitude = degrees(row.spot_latitude, 90);
  const longitude = degrees(row.spot_longitude, 180);
  const name = place(row.place_name, 120);
  const city = place(row.place_city, 80);
  const country = row.place_country_code === undefined || row.place_country_code === "" ? null : row.place_country_code;
  const day = row.taken_on ?? null;
  if (latitude === null || longitude === null || name === undefined || city === undefined ||
      (country !== null && !/^[A-Z]{2}$/.test(country)) || (day !== null && !calendarDay(day))) return null;
  return padded(JSON.stringify({
    latitude, longitude, place_city: city, place_country_code: country, place_name: name, taken_on: day,
  }), 1024);
}

function calendarDay(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const ms = Date.parse(`${value}T00:00:00.000Z`);
  return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === value;
}

/** The guesser's pin JSON, padded to 64 bytes. */
export function guessPin(lat: number | undefined, lon: number | undefined): string | null {
  const latitude = degrees(lat, 90);
  const longitude = degrees(lon, 180);
  if (latitude === null || longitude === null) return null;
  return padded(JSON.stringify({ latitude, longitude }), 64);
}

/** SecretGameProtection.piccanteNote, padded to 240 bytes. An absent note is all spaces. */
export function piccanteNote(raw: string | undefined): string | null {
  const note = raw === undefined ? "" : trimmed(raw);
  if (note === null || charLength(note) > 60 || /[\p{Cc}\u2028\u2029]/u.test(note)) return null;
  return padded(note, 240);
}

export type CreationField = "story_opening_id" | "story_opening" | "story_line" | "story_dare" | "story_dare_id" |
  "story_title" | "creature_name" | "creature_idea_id" | "creature_idea";

/** CreationGameProtection.Field: validated as `validate(_:)` and padded as `paddedBytes`. */
export function creationText(field: CreationField, raw: string): string | null {
  if (!raw || AMBIGUOUS.test(raw) || raw !== raw.trim()) return null;
  const count = charLength(raw);
  switch (field) {
    case "story_line":
      return count >= 2 && count <= 240 ? raw : null;
    case "story_title":
    case "creature_name":
      return count <= 40 ? raw : null;
    case "story_dare":
      return count >= 2 && count <= 20 && /^[\p{L}\p{M}]+$/u.test(raw) ? padded(raw, 80) : null;
    case "story_opening":
      return padded(raw, 256);
    case "creature_idea":
      return padded(raw, 128);
    case "story_opening_id":
    case "story_dare_id":
    case "creature_idea_id":
      return padded(raw, 64);
  }
}

/** Canonical base64 of 1 to `limit` bytes, or null. Legacy rows may carry line breaks. */
export function canonicalBase64(raw: string, limit: number): string | null {
  try {
    const binary = atob(raw.replace(/[\r\n\t ]/g, ""));
    return binary.length >= 1 && binary.length <= limit ? btoa(binary) : null;
  } catch {
    return null;
  }
}

function hexBytes(hex: string): number[] {
  return Array.from({ length: hex.length / 2 }, (_, i) => parseInt(hex.slice(i * 2, i * 2 + 2), 16));
}

function base64(bytes: number[]): string {
  return btoa(String.fromCharCode(...bytes));
}

export type PiccanteTiles = {
  /** One 17-byte opening per cell, base64: the chili bit, then the cell's salt. */
  openings: string[];
  /** The hider's tile and that tile's salt, base64. */
  chili: string;
  commitments: string[];
};

/**
 * The tile table of one finished hide. Salts come from the import's temporary randomness, so
 * nobody can recompute them after the page commits. Commitments follow
 * `SecretGameProtection.TileCommitment`.
 */
export async function piccanteTiles(
  entropy: string, game: string, number: number, hider: string, tile: number, cells: number,
): Promise<PiccanteTiles> {
  const openings: string[] = [];
  const commitments: string[] = [];
  let chili = "";
  for (let cell = 0; cell < cells; cell += 1) {
    const salt = (await sha256Hex(`${entropy}:${cell}`)).slice(0, 32);
    const bit = cell === tile ? 1 : 0;
    openings.push(base64([bit, ...hexBytes(salt)]));
    commitments.push(await sha256Hex(
      ["piccante_tile", game.toLowerCase(), String(number), hider.toLowerCase(), String(cell), String(bit), salt].join(":"),
    ));
    if (bit) chili = base64([tile, ...hexBytes(salt)]);
  }
  return { openings, chili, commitments };
}
