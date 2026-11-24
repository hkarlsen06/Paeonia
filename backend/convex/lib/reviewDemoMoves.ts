import { BOARD_RULES } from "./boardGameRules";
import type { BoardGameKind, BoardRules } from "./boardGames";
import { ludoMove } from "./ludo";

// How the App Store review demo partner plays the board games. Pure: the caller supplies the
// randomness, so a test can steer it.

type Picker = (rules: BoardRules<any>, state: unknown, random: () => number) => number;

const DICE_FACES = 6;
const LUDO_CHOICES = 3;

function pickOne<T>(items: readonly T[], random: () => number): T {
  if (items.length === 0) throw new Error("no legal move");
  return items[Math.floor(random() * items.length)];
}

/** The moves the rules accept, with the state each leads to. */
function legalMoves(rules: BoardRules<any>, state: unknown, moves: Iterable<number>) {
  const legal: { move: number; after: unknown }[] = [];
  for (const move of moves) {
    const after = rules.apply(state, move);
    if (after !== null) legal.push({ move, after });
  }
  return legal;
}

function range(count: number): number[] {
  return Array.from({ length: count }, (_, index) => index);
}

/** Takes a move that wins on the spot, otherwise any legal move, so the reviewer can beat it. */
const winOrRandom: Picker = (rules, state, random) => {
  const legal = legalMoves(rules, state, range(rules.moveLimit));
  const mover = rules.next(state);
  const winning = legal.filter(({ after }) => rules.outcome(after)?.winner === mover);
  return pickOne(winning.length > 0 ? winning : legal, random).move;
};

/**
 * The die is part of a Ludo move, so the demo partner rolls it here. Only a pass is legal when no
 * pawn can move with that die, so any accepted choice is also the one a player would make.
 */
const rollAndMove: Picker = (rules, state, random) => {
  const die = Math.floor(random() * DICE_FACES) + 1;
  const legal = legalMoves(rules, state, range(LUDO_CHOICES).map((choice) => ludoMove(die, choice)));
  return pickOne(legal, random).move;
};

const PICKERS: Record<BoardGameKind, Picker> = {
  connect_four: winOrRandom,
  dots_and_boxes: winOrRandom,
  ultimate_tic_tac_toe: winOrRandom,
  ludo: rollAndMove,
};

/** A legal move for the player to move in `state`. Throws when the game has none, which a game still playing never does. */
export function pickReviewDemoMove(kind: BoardGameKind, state: unknown, random: () => number): number {
  return PICKERS[kind](BOARD_RULES[kind], state, random);
}
