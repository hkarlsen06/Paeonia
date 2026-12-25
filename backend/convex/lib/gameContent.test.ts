import { describe, expect, test } from "vitest";
import { TOPIC_CATALOGS } from "./consensio";
import { EXQUISITE_CORPSE_IDEAS } from "./exquisiteCorpseIdeas";
import enWords from "../../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-en.json";
import nbWords from "../../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-nb.json";
import { STORY_OPENINGS, STORY_WORDS } from "./storyChain";

/** Words that must never reach a player. Add a word here when a native speaker finds one in a list. */
const DENIED_WORDS = ["pakkis"];

const LISTS: Record<string, unknown> = {
  "Draw & Guess words": { en: enWords, nb: nbWords },
  "Consensio topics": TOPIC_CATALOGS,
  "Story Chain openings": STORY_OPENINGS,
  "Story Chain dare words": STORY_WORDS,
  "Exquisite Corpse ideas": EXQUISITE_CORPSE_IDEAS,
};

function strings(value: unknown): string[] {
  if (typeof value === "string") return [value];
  if (Array.isArray(value)) return value.flatMap(strings);
  if (value !== null && typeof value === "object") return Object.values(value).flatMap(strings);
  return [];
}

describe("game content", () => {
  test("no list holds a denied word", () => {
    const offenders = Object.entries(LISTS).flatMap(([list, content]) => {
      const all = strings(content);
      expect(all.length, list).toBeGreaterThan(20);
      return all.filter((text) => DENIED_WORDS.some((word) => text.toLowerCase().includes(word))).map((text) => `${list}: ${text}`);
    });
    expect(
      offenders,
      "These items hold a word on DENIED_WORDS. Remove the item, and have a native speaker read the rest of the list.",
    ).toEqual([]);
  });
});
