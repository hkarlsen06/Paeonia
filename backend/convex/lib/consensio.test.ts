import { describe, expect, test } from "vitest";
import { pickTopics, pointsFor, TOPIC_CATALOGS } from "./consensio";

describe("topic catalogs", () => {
  for (const [language, catalog] of Object.entries(TOPIC_CATALOGS)) {
    test(`${language} has unique, well-formed topics`, () => {
      expect(catalog.language).toBe(language);
      expect(new Set(catalog.topics.map((topic) => topic.id)).size).toBe(catalog.topics.length);
      expect(new Set(catalog.topics.map((topic) => topic.subject.toLowerCase())).size).toBe(catalog.topics.length);
      for (const topic of catalog.topics) {
        expect(topic.id).toMatch(/^[a-z0-9]+(_[a-z0-9]+)*$/);
        expect(topic.subject.length, topic.id).toBeGreaterThanOrEqual(2);
        expect(topic.subject.length, topic.id).toBeLessThanOrEqual(60);
        expect(Math.min(topic.left.length, topic.right.length), topic.id).toBeGreaterThanOrEqual(1);
        expect(Math.max(topic.left.length, topic.right.length), topic.id).toBeLessThanOrEqual(24);
        expect(topic.left.toLowerCase(), topic.id).not.toBe(topic.right.toLowerCase());
        expect(topic.subject, topic.id).not.toMatch(/\?/);
      }
    });
  }

  test("no topic speaks as the partner", () => {
    const firstPerson = { en: /\b(i|me|my|mine|we|us|our|ours)\b/i, nb: /\b(jeg|meg|min|mitt|mine|vi|oss|vår|vårt|våre)\b/i };
    for (const [language, catalog] of Object.entries(TOPIC_CATALOGS) as [keyof typeof firstPerson, (typeof TOPIC_CATALOGS)["en"]][]) {
      for (const topic of catalog.topics) {
        expect(`${topic.subject} | ${topic.left} | ${topic.right}`, topic.id).not.toMatch(firstPerson[language]);
      }
    }
  });
});

describe("pickTopics", () => {
  test("offers three unused topics, and starts over when fewer than three are left", () => {
    const all = TOPIC_CATALOGS.en.topics.map((topic) => topic.id);
    const fresh = pickTopics("en", new Set(all.slice(0, -10)));
    expect(fresh.reset).toBe(false);
    expect(fresh.choices.every((choice) => all.slice(-10).includes(choice.topic_id))).toBe(true);
    expect(pickTopics("en", new Set(all.slice(0, -2))).reset).toBe(true);
  });
});

test("pointsFor", () => {
  expect([0, 3, 4, 7, 8, 11, 12, 15, 16, 19, 20, 100].map(pointsFor)).toEqual([5, 5, 4, 4, 3, 3, 2, 2, 1, 1, 0, 0]);
});
