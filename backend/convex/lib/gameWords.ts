export type GameLanguage = "en" | "nb";

/** Points a correct guess is worth. A custom word counts as medium. */
export const DIFFICULTY_POINTS = { easy: 1, medium: 2, hard: 3, custom: 2 } as const;
