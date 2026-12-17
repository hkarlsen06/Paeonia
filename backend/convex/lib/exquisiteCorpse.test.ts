import { describe, expect, test } from "vitest";
import {
  canSeePartContent,
  hasStrip,
  ideaCatalog,
  isPartIndex,
  PART_NAMES,
  partJson,
  progressAfter,
  turnPushPart,
} from "./exquisiteCorpse";
import { EXQUISITE_CORPSE_IDEAS, type Idea, type IdeaLanguage } from "./exquisiteCorpseIdeas";

const LANGUAGES: IdeaLanguage[] = ["en", "nb"];
const ids = (list: readonly Idea[]) => list.map((idea) => idea.id);

describe("idea lists", () => {
  test("every real list has unique ids and text", () => {
    for (const language of LANGUAGES) {
      PART_NAMES.forEach((part, partIndex) => {
        const list = ideaCatalog(language, partIndex);
        expect(new Set(ids(list)).size, `${language} ${part} ids`).toBe(list.length);
        expect(list.every((idea) => idea.text.trim() !== ""), `${language} ${part} text`).toBe(true);
        expect(list).toEqual(EXQUISITE_CORPSE_IDEAS[language][part]);
      });
    }
  });
});

describe("part progression", () => {
  const start = { figure_number: 1, figures_finished: 0 };
  const people = { drawer: "alice", partner: "bob" };

  test("the head, the body and the legs move on inside the same figure and pass the turn", () => {
    expect(progressAfter(start, 0, "fig", people)).toEqual({
      figureFinished: false,
      turn_user_id: "bob",
      figure_id: "fig",
      figure_number: 1,
      part_index: 1,
      figures_finished: 0,
    });
    expect(progressAfter(start, 1, "fig", people)).toMatchObject({ figureFinished: false, turn_user_id: "bob", figure_id: "fig", part_index: 2 });
    expect(progressAfter(start, 2, "fig", people)).toMatchObject({ figureFinished: false, turn_user_id: "bob", figure_id: "fig", part_index: 3 });
  });

  test("the feet finish the figure, and the feet drawer keeps the turn to start the next one with the head", () => {
    expect(progressAfter(start, 3, "fig", people)).toEqual({
      figureFinished: true,
      turn_user_id: "alice",
      figure_id: undefined,
      figure_number: 2,
      part_index: 0,
      figures_finished: 1,
    });
  });

  test("the starter draws the head and the legs, the partner the body and the feet, and the roles swap each figure", () => {
    let game = { ...start };
    let turn = "alice";
    const drawers: string[][] = [];
    for (let figure = 1; figure <= 2; figure++) {
      const parts: string[] = [];
      for (const partIndex of [0, 1, 2, 3]) {
        parts.push(turn);
        const next = progressAfter(game, partIndex, `fig-${figure}`, { drawer: turn, partner: turn === "alice" ? "bob" : "alice" });
        game = { figure_number: next.figure_number, figures_finished: next.figures_finished };
        turn = next.turn_user_id;
      }
      drawers.push(parts);
    }
    expect(drawers).toEqual([
      ["alice", "bob", "alice", "bob"],
      ["bob", "alice", "bob", "alice"],
    ]);
    expect(game).toEqual({ figure_number: 3, figures_finished: 2 });
    expect(turn).toBe("alice");
  });

  test("only the head, the body and the legs leave a strip", () => {
    expect([0, 1, 2, 3].map(hasStrip)).toEqual([true, true, true, false]);
    expect([-1, 0, 3, 4, 1.5, Number.NaN].map(isPartIndex)).toEqual([false, true, true, false, false, false]);
  });

  test("the turn push names the part that is now the partner's turn", () => {
    expect(turnPushPart(0)).toBe("body");
    expect(turnPushPart(1)).toBe("legs");
    expect(turnPushPart(2)).toBe("feet");
  });
});

describe("hiding", () => {
  const part = {
    id: "part-1",
    part_index: 1,
    drawer_user_id: "alice",
    created_at: "2026-10-10T12:00:00.000Z",
    strip_media_asset_id: "strip-1",
    drawing_media_asset_id: "drawing-1",
    idea_id: "body-robot",
    idea_text: "a robot",
  };

  test("the drawer sees the drawing and the idea of their own part", () => {
    expect(partJson(part, "alice", false)).toMatchObject({
      drawing_media_asset_id: "drawing-1",
      strip_media_asset_id: "strip-1",
      idea: { id: "body-robot", text: "a robot" },
    });
  });

  test("the partner gets the strip but neither the drawing nor the idea until the figure is finished", () => {
    expect(partJson(part, "bob", false)).toEqual({
      id: "part-1",
      part_index: 1,
      drawer_user_id: "alice",
      created_at: "2026-10-10T12:00:00.000Z",
      strip_media_asset_id: "strip-1",
      drawing_media_asset_id: null,
      idea: null,
    });
    expect(partJson(part, "bob", true)).toMatchObject({ drawing_media_asset_id: "drawing-1", idea: { text: "a robot" } });
  });

  test("the feet have no strip, and a part without an idea shows none", () => {
    const feet = { ...part, part_index: 3, strip_media_asset_id: undefined, idea_id: undefined, idea_text: undefined };
    expect(partJson(feet, "alice", true)).toMatchObject({ strip_media_asset_id: null, idea: null });
  });

  test("a finished figure shows everything to both partners", () => {
    expect(canSeePartContent(part, "bob", true)).toBe(true);
    expect(canSeePartContent(part, "bob", false)).toBe(false);
    expect(canSeePartContent(part, "alice", false)).toBe(true);
  });
});
