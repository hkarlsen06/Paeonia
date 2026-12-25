import { describe, expect, test } from "vitest";
import enWords from "../../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-en.json";
import nbWords from "../../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-nb.json";
import type { GameLanguage } from "./gameWords";

/** The app's lists, which the phones pick from. */
const WORD_CATALOGS = { en: enWords, nb: nbWords };

const ALPHABETS: Record<GameLanguage, RegExp> = { en: /^[a-z]+$/, nb: /^[a-zæøå]+$/ };

describe.each(["en", "nb"] as const)("word list %s", (language) => {
  const catalog = WORD_CATALOGS[language];

  test("has unique lowercase ascii slug ids", () => {
    const ids = catalog.words.map((word) => word.id);
    expect(ids.filter((id) => !/^[a-z0-9]+(?:[-_][a-z0-9]+)*$/.test(id))).toEqual([]);
    expect(ids.filter((id, index) => ids.indexOf(id) !== index)).toEqual([]);
  });

  test("has lowercase words of 3 to 14 letters in at most two words", () => {
    const bad = catalog.words.filter((word) => {
      const parts = word.text.split(" ");
      const letters = word.text.replace(/ /g, "");
      return (
        word.text !== word.text.toLowerCase() ||
        parts.length > 2 ||
        parts.some((part) => !ALPHABETS[language].test(part)) ||
        [...letters].length < 3 ||
        [...letters].length > 14 ||
        !["easy", "medium", "hard"].includes(word.difficulty)
      );
    });
    expect(bad).toEqual([]);
  });

  test("does not repeat a word", () => {
    const texts = catalog.words.map((word) => word.text);
    expect(texts.filter((text, index) => texts.indexOf(text) !== index)).toEqual([]);
  });
});
