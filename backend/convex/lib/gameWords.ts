import enWords from "../../games/words/en.json";
import nbWords from "../../games/words/nb.json";

export type GameLanguage = "en" | "nb";
export type WordDifficulty = "easy" | "medium" | "hard";
export type WordEntry = { id: string; text: string; difficulty: WordDifficulty };
export type WordCatalog = { language: GameLanguage; words: WordEntry[] };

export const WORD_DIFFICULTIES: readonly WordDifficulty[] = ["easy", "medium", "hard"];

/** Points a correct guess is worth. A custom word counts as medium. */
export const DIFFICULTY_POINTS = { easy: 1, medium: 2, hard: 3, custom: 2 } as const;

/** Source files: `backend/games/words/<language>.json`. */
export const WORD_CATALOGS: Record<GameLanguage, WordCatalog> = {
  en: enWords as WordCatalog,
  nb: nbWords as WordCatalog,
};
