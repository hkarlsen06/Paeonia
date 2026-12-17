import { api } from "./_generated/api";
import type { enrollPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { SEALED_TEXT_BYTES } from "./lib/drawAndGuess";
import { newUuid } from "./lib/ids";
import { op } from "./media.testing";

export type Player = Awaited<ReturnType<typeof enrollPair>>["alice"];

/** What the phones do with words: both sides normalize, then compare keyed codes. The server never sees the text. */
export const normalize = (text: string) => text.trim().replace(/\s+/g, " ").toLowerCase();
export const padded = (text: string) => text.padEnd(SEALED_TEXT_BYTES);
export const answerTag = (text: string) => sha256Hex(`answer:${normalize(text)}`);
export const WORD = { easy: "cat", medium: "bicycle", hard: "lighthouse" } as const;

/** The arguments of a sealed pick. The word of an offered choice is fixed per difficulty. */
export async function pickArgs(
  user: Player, gameId: string, choice: "easy" | "medium" | "hard" | "custom", custom?: string, roundId = newUuid(),
  language?: "en" | "nb",
) {
  const word = choice === "custom" ? normalize(custom ?? "") : WORD[choice];
  return {
    word,
    args: {
      ...op(),
      p_game_id: gameId,
      p_round_id: roundId,
      p_choice: choice,
      p_language: choice === "custom" ? null : language ?? (await user.as.query(api.drawAndGuess.get_draw_and_guess, {})).settings!.language,
      p_sealed_word: await user.seal("draw_guess_word", roundId, roundId, padded(word)),
      p_word_tag: await answerTag(word),
    },
  };
}

export async function pick(user: Player, gameId: string, choice: "easy" | "medium" | "hard" | "custom", custom?: string, roundId = newUuid()) {
  const { word, args } = await pickArgs(user, gameId, choice, custom, roundId);
  const result = await user.as.mutation(api.drawAndGuess.pick_draw_word, args);
  // The server holds only the sealed word. The test remembers the word it chose.
  return { ...result, word };
}

/** The arguments of a sealed guess. */
export async function guessArgs(user: Player, roundId: string, text: string, extra: Record<string, number | null> = {}) {
  const guessId = newUuid();
  return {
    ...op(),
    p_round_id: roundId,
    p_guess_id: guessId,
    p_sealed_guess: await user.seal("draw_guess_guess", roundId, guessId, padded(normalize(text))),
    p_guess_tag: await answerTag(text),
    ...extra,
  };
}
