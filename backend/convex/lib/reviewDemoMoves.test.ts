import { describe, expect, test } from "vitest";
import { BOARD_RULES } from "./boardGameRules";
import { rulesFor } from "./boardGameStore";
import { replay } from "./boardGames";
import { ludoDecode } from "./ludo";
import { pickReviewDemoMove } from "./reviewDemoMoves";

describe("pickReviewDemoMove", () => {
  test("Connect Four takes a win when one is there, whatever the dice say", () => {
    // Player one has three discs in column 0 and player two three in column 1.
    const state = replay(BOARD_RULES.connect_four, [0, 1, 0, 1, 0, 1]);
    for (const random of [0, 0.5, 0.999]) {
      expect(pickReviewDemoMove("connect_four", state, () => random)).toBe(0);
    }
  });

  test("Ludo rolls the die itself and only passes when no pawn can move", () => {
    const state = BOARD_RULES.ludo.initial();
    // A 4 with every pawn in the base leaves only the pass.
    expect(ludoDecode(pickReviewDemoMove("ludo", state, () => 0.5))).toEqual({ die: 4, choice: 2 });
    // A 6 brings a pawn out, and the second random number picks which one.
    expect(ludoDecode(pickReviewDemoMove("ludo", state, sequence(0.99, 0)))).toEqual({ die: 6, choice: 0 });
    expect(ludoDecode(pickReviewDemoMove("ludo", state, sequence(0.99, 0.99)))).toEqual({ die: 6, choice: 1 });
  });

  test("every pick is a move the rules accept", () => {
    for (const kind of ["connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo"] as const) {
      const rules = rulesFor(kind);
      let state = rules.initial();
      let seed = 7;
      const random = () => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646;
      while (rules.outcome(state) === null) {
        state = rules.apply(state, pickReviewDemoMove(kind, state, random))!;
        expect(state).not.toBeNull();
      }
    }
  });
});

function sequence(...values: number[]): () => number {
  let index = 0;
  return () => values[Math.min(index++, values.length - 1)];
}
