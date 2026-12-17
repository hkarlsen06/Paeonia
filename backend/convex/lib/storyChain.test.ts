import type { ConvexError } from "convex/values";
import { describe, expect, test } from "vitest";
import { canEndAt, mustEndAt, STORY_OPENINGS, STORY_WORDS } from "./storyChain";
import type { GameLanguage } from "./gameWords";
import { collapseWhitespace, requireGameTitle } from "./text";

const LANGUAGES = ["en", "nb"] as const satisfies readonly GameLanguage[];

/** Whole-word pronoun matchers. `\b` only knows ASCII letters, so Norwegian uses lookarounds. */
const FORBIDDEN_PRONOUNS: Record<GameLanguage, RegExp> = {
  en: /(?<![\p{L}])(?:i|me|my|mine|we|us|our|ours|you|your|yours)(?![\p{L}])/iu,
  nb: /(?<![\p{L}])(?:jeg|meg|min|mitt|mine|vi|oss|vår|vårt|våre|du|deg|din|ditt|dine|dere)(?![\p{L}])/iu,
};

const WORD_LETTERS: Record<GameLanguage, RegExp> = { en: /^[a-z]+$/, nb: /^[a-zæøå]+$/ };

/** English nouns whose plural changes the stem, plus compounds that end in a changing noun. */
const BLOCKED_EN = [
  "knife", "leaf", "wolf", "mouse", "goose", "tooth", "story", "city", "butterfly", "party", "cherry",
  "snowman", "firefly", "cactus", "bakery", "shelf", "scarf", "bookshelf", "fairy", "baby", "puppy",
  "family", "berry", "daisy", "foot", "woman", "child",
];

/** Norwegian nouns with a vowel change or a dropped e in the plural or definite form. */
const BLOCKED_NB = [
  "bok", "bøker", "mann", "menn", "hånd", "hender", "fot", "føtter", "tann", "tenner", "natt", "netter",
  "bror", "brødre", "datter", "døtre", "sykkel", "nøkkel", "himmel", "vinter", "sommer", "finger",
  "helikopter", "anker", "strand", "gulrot", "badeand", "fiskestang", "museum", "teater", "støvel", "vaffel",
];
const BLOCKED_NB_ENDINGS = ["bok", "mann", "hånd", "fot", "tann", "natt", "bror", "datter", "stang", "rot", "and", "tå"];

function failure(fn: () => unknown): ConvexError<{ code: string; message: string }> {
  try {
    fn();
  } catch (error) {
    return error as ConvexError<{ code: string; message: string }>;
  }
  throw new Error("expected the call to throw");
}

const codePoints = (text: string) => [...text].length;

describe.each(LANGUAGES)("openings %s", (language) => {
  const openings = STORY_OPENINGS[language];

  test("has unique snake_case ascii ids and unique texts", () => {
    const ids = openings.map((opening) => opening.id);
    const texts = openings.map((opening) => opening.text);
    expect(ids.filter((id) => !/^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(id))).toEqual([]);
    expect(ids.filter((id, index) => ids.indexOf(id) !== index)).toEqual([]);
    expect(texts.filter((text, index) => texts.indexOf(text) !== index)).toEqual([]);
  });

  test("is one sentence of at most 120 characters that starts with a capital and ends with a period", () => {
    const bad = openings.filter(
      (opening) =>
        codePoints(opening.text) > 120 ||
        !opening.text.endsWith(".") ||
        /[.!?]/.test(opening.text.slice(0, -1)) ||
        !/^\p{Lu}/u.test(opening.text) ||
        opening.text !== collapseWhitespace(opening.text),
    );
    expect(bad).toEqual([]);
  });

  test("avoids dashes and curly quotes", () => {
    expect(openings.filter((opening) => /[–—‘’“”]/.test(opening.text))).toEqual([]);
  });

  test("never speaks as or to a person", () => {
    expect(openings.filter((opening) => FORBIDDEN_PRONOUNS[language].test(opening.text))).toEqual([]);
  });
});

describe.each(LANGUAGES)("dare words %s", (language) => {
  const words = STORY_WORDS[language];

  test("has unique ascii ids that follow the word", () => {
    const ids = words.map((word) => word.id);
    expect(ids.filter((id) => !/^[a-z]+$/.test(id))).toEqual([]);
    expect(ids.filter((id, index) => ids.indexOf(id) !== index)).toEqual([]);
    const idOf = (text: string) => text.replace(/æ/g, "ae").replace(/ø/g, "o").replace(/å/g, "aa");
    expect(words.filter((word) => word.id !== idOf(word.text))).toEqual([]);
  });

  test("does not repeat a word", () => {
    const texts = words.map((word) => word.text);
    expect(texts.filter((text, index) => texts.indexOf(text) !== index)).toEqual([]);
  });

  test("has lowercase single words of 4 to 14 letters", () => {
    const bad = words.filter(
      (word) => !WORD_LETTERS[language].test(word.text) || codePoints(word.text) < 4 || codePoints(word.text) > 14,
    );
    expect(bad).toEqual([]);
  });

  test("is one lowercase word of 2 to 20 letters, as a dare word must be", () => {
    expect(words.filter((word) => !/^\p{L}{2,20}$/u.test(word.text) || word.text !== word.text.toLowerCase().normalize("NFC"))).toEqual([]);
  });
});

describe("dare words whose forms keep the stem", () => {
  const texts = (language: GameLanguage) => STORY_WORDS[language].map((word) => word.text);

  test("English avoids irregular plurals", () => {
    const words = texts("en");
    expect(words.filter((word) => BLOCKED_EN.includes(word))).toEqual([]);
    expect(words.filter((word) => /[^aeiou]y$/.test(word))).toEqual([]);
    expect(words.filter((word) => /(?:[^f]f|fe)$/.test(word) && word !== "giraffe")).toEqual([]);
    expect(words.filter((word) => /(?:man|tooth|foot|mouse|goose)$/.test(word))).toEqual([]);
  });

  test("Norwegian avoids vowel changes and dropped e", () => {
    const words = texts("nb");
    expect(words.filter((word) => BLOCKED_NB.includes(word))).toEqual([]);
    expect(words.filter((word) => BLOCKED_NB_ENDINGS.some((ending) => word.endsWith(ending)))).toEqual([]);
    expect(words.filter((word) => /(?:el|er|en|e)$/.test(word))).toEqual([]);
  });
});

describe("collapseWhitespace", () => {
  test.each([
    ["  hello  ", "hello"],
    ["a   b", "a b"],
    ["a\n\nb", "a b"],
    ["  one\ttwo \r\n three\n", "one two three"],
    ["a  b", "a b"],
    ["", ""],
    [" \n\t ", ""],
  ])("%j", (input, expected) => {
    expect(collapseWhitespace(input)).toBe(expected);
  });
});

describe("requireGameTitle", () => {
  const message = "story title must be 1 to 40 characters";

  test("returns the normalized title", () => {
    expect(requireGameTitle("  The  goat\nand the bus ", "story title")).toBe("The goat and the bus");
    expect(requireGameTitle("Å", "story title")).toBe("Å");
  });

  test.each([[""], ["   "], ["\n\t"]])("rejects %j", (input) => {
    expect(failure(() => requireGameTitle(input, "story title")).data).toEqual({ code: "23514", message });
  });

  test("accepts 40 characters and rejects 41", () => {
    expect(requireGameTitle("a".repeat(40), "story title")).toBe("a".repeat(40));
    expect(failure(() => requireGameTitle("a".repeat(41), "story title")).data).toEqual({ code: "23514", message });
  });

  test("counts emoji as one character each", () => {
    expect(requireGameTitle("😀".repeat(40), "story title")).toBe("😀".repeat(40));
    expect(failure(() => requireGameTitle("😀".repeat(41), "story title")).data).toEqual({ code: "23514", message });
  });
});

describe("canEndAt and mustEndAt", () => {
  test("a line may end the story from line 8", () => {
    expect(canEndAt(1)).toBe(false);
    expect(canEndAt(7)).toBe(false);
    expect(canEndAt(8)).toBe(true);
    expect(canEndAt(19)).toBe(true);
    expect(canEndAt(20)).toBe(true);
  });

  test("line 20 must end the story", () => {
    expect(mustEndAt(8)).toBe(false);
    expect(mustEndAt(19)).toBe(false);
    expect(mustEndAt(20)).toBe(true);
    expect(mustEndAt(21)).toBe(true);
  });
});
