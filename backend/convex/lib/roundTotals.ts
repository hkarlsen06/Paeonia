import { v, type Validator } from "convex/values";

// Running totals over a game's rounds, kept on the game row so a history page doesn't read every
// round ever played. `countRounds` is the only code that makes them.
//
// `counted_through` is the last round the totals hold. A finished round never changes what it
// counts for, so the rounds after it are all that is left to add. That covers every way the totals
// can lag: a game from before they existed, a round that was skipped or retired, a restored
// backup, and rounds played on an older deploy. Only deleting or rolling back finished rounds by hand
// breaks them. Clear `round_totals` on the game row then, and they build up again.
//
// Rollback: keep `round_totals` in the schema of `games` and `consensio_games`, or the deploy fails
// on rows that have it. Nothing needs clearing before this code is deployed again.

/** The most rounds one write adds. A couple's first write after years without totals stays small, and later ones go on. */
export const ROUNDS_COUNTED_PER_WRITE = 200;

export type RoundTotals<Counts> = { counted_through: number; by_user: Record<string, Counts> };

/** The `round_totals` field of a game table. */
export const roundTotals = <Counts extends Validator<any, "required", any>>(counts: Counts) =>
  v.optional(v.object({ counted_through: v.number(), by_user: v.record(v.string(), counts) }));

/**
 * The stored totals with the rounds after them added. `after` reads the game's rounds past a round
 * number, oldest first. To store the result, pass `limit`: it then stops at the first round still
 * in play. Without one it counts every round, for a read.
 */
export async function countRounds<Round extends { round_number: number }, Counts extends object>(
  stored: RoundTotals<Counts> | undefined,
  game: {
    after: (roundNumber: number) => { take(n: number): Promise<Round[]>; collect(): Promise<Round[]> };
    isFinished: (round: Round) => boolean;
    add: (round: Round, countsOf: (userId: string) => Counts) => void;
    zero: Counts;
  },
  limit?: number,
): Promise<RoundTotals<Counts>> {
  const totals: RoundTotals<Counts> = { counted_through: stored?.counted_through ?? -1, by_user: {} };
  for (const [userId, counts] of Object.entries(stored?.by_user ?? {})) totals.by_user[userId] = { ...counts };
  const countsOf = (userId: string) => (totals.by_user[userId] ??= { ...game.zero });

  const later = game.after(totals.counted_through);
  for (const round of limit === undefined ? await later.collect() : await later.take(limit)) {
    if (game.isFinished(round)) {
      game.add(round, countsOf);
      totals.counted_through = round.round_number;
    } else if (limit !== undefined) break;
  }
  return totals;
}
