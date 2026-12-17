import { describe, expect, test } from "vitest";
import { coupleMac, wordTagsFor } from "../wordGames.testHelpers";
import { levenshteinAtMostOne, matchKey, normalizeWord, sealedRoundOutcome, stemKey } from "./mindMeld";

const mac = coupleMac();
const ROUND = "00000000-0000-4000-8000-000000000001";

/** The outcome the server reaches from the tags the two phones send for these words. */
async function roundOutcome(first: string, second: string) {
  return sealedRoundOutcome(
    await wordTagsFor(mac, ROUND, "00000000-0000-4000-8000-00000000000a", first),
    await wordTagsFor(mac, ROUND, "00000000-0000-4000-8000-00000000000b", second),
  );
}

describe("normalizeWord", () => {
  test("trims and collapses whitespace to single spaces", () => {
    expect(normalizeWord("  ice   cream \n")).toBe("ice cream");
    expect(normalizeWord("New\tYork")).toBe("New York");
    expect(normalizeWord("a  b")).toBe("a b");
    expect(normalizeWord("   ")).toBe("");
  });

  test("keeps case and accents as typed", () => {
    expect(normalizeWord(" Blåbær ")).toBe("Blåbær");
  });
});

describe("matchKey", () => {
  test("ignores case, spaces, hyphens, and punctuation", () => {
    expect(matchKey("Ice cream")).toBe("icecream");
    expect(matchKey("ice-cream")).toBe("icecream");
    expect(matchKey("is krem")).toBe("iskrem");
    expect(matchKey("rock'n’roll")).toBe("rocknroll");
  });

  test("spells the Nordic letters out", () => {
    expect(matchKey("Blåbær")).toBe("blaabaer");
    expect(matchKey("Ærlig")).toBe("aerlig");
    expect(matchKey("Ålesund")).toBe("aalesund");
    expect(matchKey("Øl")).toBe("oel");
    expect(matchKey("Käse")).toBe("kaese");
    expect(matchKey("Köln")).toBe("koeln");
  });

  test("spells the Nordic letters out when they carry a second accent", () => {
    expect(matchKey("ǻl")).toBe(matchKey("ål"));
    expect(matchKey("ǻl")).toBe("aal");
    expect(matchKey("ǟ")).toBe("ae");
    // A ring and a diaeresis on one a spell it out once, as the phone does.
    expect(matchKey("a\u030a\u0308l")).toBe("aal");
    expect(matchKey("ȫ")).toBe("oe");
    expect(matchKey("ǿ")).toBe("oe");
    expect(matchKey("ǽ")).toBe("ae");
    expect(matchKey("Å")).toBe("aa");
    // A plain a and o with another accent stay a and o.
    expect(matchKey("áéíóú")).toBe("aeiou");
    expect(matchKey("õ")).toBe("o");
  });

  test("strips accents, also from decomposed input", () => {
    expect(matchKey("café")).toBe("cafe");
    expect(matchKey("café")).toBe("cafe");
    expect(matchKey("Über")).toBe("uber");
    // a + combining ring above is å
    expect(matchKey("å")).toBe("aa");
  });

  test("folds compatibility forms", () => {
    expect(matchKey("ｆｉｓｈ")).toBe("fish");
    expect(matchKey("ﬁsh")).toBe("fish");
  });

  test("keeps digits and letters of other alphabets", () => {
    expect(matchKey("R2-D2")).toBe("r2d2");
    expect(matchKey("Дом")).toBe("дом");
    expect(matchKey("寿司")).toBe("寿司");
  });

  test("keys that match are the same for each spelling of a word", () => {
    expect(matchKey("Blåbær")).toBe(matchKey("blaabaer"));
    expect(matchKey("Ærlig")).toBe(matchKey("aerlig"));
    expect(matchKey("café")).toBe(matchKey("cafe"));
  });
});

describe("stemKey", () => {
  test("drops the first matching ending", () => {
    expect(stemKey("dogs")).toBe("dog");
    expect(stemKey("hunden")).toBe("hund");
    expect(stemKey("hestene")).toBe("hest");
    expect(stemKey("jentene")).toBe("jent");
    expect(stemKey("puppies")).toBe("puppy");
    expect(stemKey("boxes")).toBe("box");
    expect(stemKey("lamper")).toBe("lamp");
    expect(stemKey("huset")).toBe("hus");
    expect(stemKey("bluse")).toBe("blus");
    expect(stemKey("katta")).toBe("kat");
  });

  test("drops word-forming endings and one letter of a doubled last letter", () => {
    expect(stemKey("kidnapping")).toBe("kidnap");
    expect(stemKey("kidnapper")).toBe("kidnap");
    expect(stemKey("kidnappers")).toBe("kidnap");
    expect(stemKey("kidnapped")).toBe("kidnap");
    expect(stemKey("kidnappingen")).toBe("kidnap");
    expect(stemKey("teaching")).toBe("teach");
    expect(stemKey("feelings")).toBe("feel");
    expect(stemKey("spennende")).toBe("spen");
    expect(stemKey("svoemminger")).toBe("svoem");
  });

  test("keeps at least 3 characters and moves on to a shorter ending", () => {
    expect(stemKey("pies")).toBe("pie");
    expect(stemKey("bus")).toBe("bus");
    expect(stemKey("as")).toBe("as");
    expect(stemKey("ene")).toBe("ene");
    expect(stemKey("ocean")).toBe("ocean");
  });

  test("counts characters, not UTF-16 units", () => {
    // Two letters outside the basic plane and an s are three characters, so the s stays.
    expect(stemKey("𐐨𐐩s")).toBe("𐐨𐐩s");
    expect(stemKey("𐐨𐐩𐐨s")).toBe("𐐨𐐩𐐨");
  });
});

describe("levenshteinAtMostOne", () => {
  test("accepts equal words and one added, removed, or changed letter", () => {
    expect(levenshteinAtMostOne("house", "house")).toBe(true);
    expect(levenshteinAtMostOne("house", "horse")).toBe(true);
    expect(levenshteinAtMostOne("ocean", "oceans")).toBe(true);
    expect(levenshteinAtMostOne("oceans", "ocean")).toBe(true);
    expect(levenshteinAtMostOne("ocan", "ocean")).toBe(true);
    expect(levenshteinAtMostOne("ocean", "ocea")).toBe(true);
    expect(levenshteinAtMostOne("", "a")).toBe(true);
  });

  test("refuses two edits", () => {
    expect(levenshteinAtMostOne("house", "mouse2")).toBe(false);
    expect(levenshteinAtMostOne("ocean", "oceanic")).toBe(false);
    expect(levenshteinAtMostOne("abcde", "abdce")).toBe(false);
    expect(levenshteinAtMostOne("abcde", "xbcdx")).toBe(false);
    expect(levenshteinAtMostOne("a", "abc")).toBe(false);
  });
});

describe("roundOutcome", () => {
  test("equal keys match", async () => {
    expect(await roundOutcome("Ice cream", "icecream")).toBe("match");
    expect(await roundOutcome("is krem", "iskrem")).toBe("match");
    expect(await roundOutcome("Blåbær", "blaabaer")).toBe("match");
    expect(await roundOutcome("Ærlig", "aerlig")).toBe("match");
    expect(await roundOutcome("café", "cafe")).toBe("match");
    expect(await roundOutcome("FISH", "fish")).toBe("match");
  });

  test("the same stem is a near miss", async () => {
    expect(await roundOutcome("dog", "dogs")).toBe("near");
    expect(await roundOutcome("hund", "hunden")).toBe("near");
    expect(await roundOutcome("hest", "hestene")).toBe("near");
    expect(await roundOutcome("puppies", "puppy")).toBe("near");
    expect(await roundOutcome("KIDNAPPING", "KIDNAPPER")).toBe("near");
    expect(await roundOutcome("kidnap", "kidnapped")).toBe("near");
    expect(await roundOutcome("teacher", "teaching")).toBe("near");
    expect(await roundOutcome("runner", "running")).toBe("near");
    expect(await roundOutcome("dance", "dancing")).toBe("near");
    expect(await roundOutcome("løper", "løping")).toBe("near");
    expect(await roundOutcome("spennende", "spenning")).toBe("near");
  });

  test("one letter apart is a near miss when both keys have 5 letters or more", async () => {
    expect(await roundOutcome("house", "horse")).toBe("near");
    expect(await roundOutcome("ocean", "oceam")).toBe("near");
  });

  test("short words one letter apart are a miss", async () => {
    expect(await roundOutcome("cat", "car")).toBe("miss");
    expect(await roundOutcome("dog", "dig")).toBe("miss");
    expect(await roundOutcome("moon", "mood")).toBe("miss");
    expect(await roundOutcome("house", "cat")).toBe("miss");
  });

  test("different words are a miss", async () => {
    expect(await roundOutcome("ocean", "sushi")).toBe("miss");
    expect(await roundOutcome("salt", "fish")).toBe("miss");
  });

  test("words of another alphabet compare by their own letters", async () => {
    expect(matchKey("дом")).not.toBe("");
    expect(matchKey("кот")).not.toBe("");
    expect(await roundOutcome("дом", "кот")).toBe("miss");
    expect(await roundOutcome("дом", "Дом")).toBe("match");
  });

  test("keys give the same answer as the words they come from", async () => {
    expect(await roundOutcome(matchKey("Blåbær"), matchKey("blaabaer"))).toBe("match");
    expect(await roundOutcome(matchKey("hund"), matchKey("hunden"))).toBe("near");
    expect(await roundOutcome(matchKey("ocean"), matchKey("sushi"))).toBe("miss");
  });
});
